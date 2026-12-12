#!/usr/bin/env python3
"""Upload App Store storefront screenshots for Fish Counter Watch via ASC API.

Usage: python3 scripts/asc_store_screenshots.py <root-dir>

<root-dir> contains one subdirectory per screenshot display type, e.g.
  APP_IPHONE_69/01-home.png, 02-detail.png, ...
  APP_IPHONE_67/...
  APP_WATCH_SERIES_10/...
Files inside a directory are uploaded in filename order (display order).
Existing screenshots in each set are deleted first (replace semantics),
so re-runs converge to the same state.

Targets the editable (PREPARE_FOR_SUBMISSION) version's ja localization.
Auth: ES256 JWT, same method as scripts/asc_subscriptions.py.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
"""
import base64
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "com.kakihara1124.fishcounterwatch"
LOCALE = "ja"

failures = []


def make_jwt(key_path):
    def b64url(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    now = int(time.time())
    payload = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"}
    signing_input = (
        b64url(json.dumps(header, separators=(",", ":")).encode())
        + "."
        + b64url(json.dumps(payload, separators=(",", ":")).encode())
    ).encode()
    tmpdir = os.environ.get("RUNNER_TEMP", "/tmp")
    si_path = os.path.join(tmpdir, "asc_signing_input.txt")
    sig_path = os.path.join(tmpdir, "asc_sig.der")
    with open(si_path, "wb") as f:
        f.write(signing_input)
    subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path, "-out", sig_path, si_path], check=True)
    der = open(sig_path, "rb").read()

    def read_len(buf, i):
        b = buf[i]
        if b < 0x80:
            return b, i + 1
        n = b & 0x7F
        return int.from_bytes(buf[i + 1 : i + 1 + n], "big"), i + 1 + n

    assert der[0] == 0x30, "unexpected signature format"
    _, idx = read_len(der, 1)
    vals = []
    for _ in range(2):
        assert der[idx] == 0x02, "unexpected signature format"
        ln, j = read_len(der, idx + 1)
        v = der[j : j + ln].lstrip(b"\x00")
        vals.append(v.rjust(32, b"\x00"))
        idx = j + ln
    token = signing_input.decode() + "." + b64url(vals[0] + vals[1])
    print("JWT generated (value not shown)")
    return token


class Client:
    def __init__(self, token):
        self.token = token

    def request(self, method, path, params=None, body=None):
        url = BASE + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", f"Bearer {self.token}")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req) as resp:
                raw = resp.read().decode()
                return resp.status, json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            raw = e.read().decode()
            try:
                parsed = json.loads(raw) if raw else {}
            except json.JSONDecodeError:
                parsed = {"raw": raw[:500]}
            return e.code, parsed

    def get_all(self, path, params=None):
        items, url_params = [], dict(params or {})
        while True:
            status, data = self.request("GET", path, params=url_params)
            if status >= 300 or data.get("errors"):
                return items, status, data
            items.extend(data.get("data", []))
            nxt = (data.get("links") or {}).get("next")
            if not nxt:
                return items, status, data
            parsed = urllib.parse.urlparse(nxt)
            path = parsed.path
            url_params = dict(urllib.parse.parse_qsl(parsed.query))


def report_errors(label, status, data):
    errs = data.get("errors") or []
    if not errs:
        msg = f"{label}: HTTP {status} (no error details)"
        print(f"  !! {msg}")
        failures.append(msg)
        return
    for e in errs:
        msg = f"{label}: HTTP {status} code={e.get('code')} title={e.get('title')} detail={e.get('detail')}"
        print(f"  !! {msg}")
        failures.append(msg)


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def upload_file(operations, file_bytes):
    for op in operations:
        url = op["url"]
        method = op.get("method", "PUT")
        offset = op.get("offset", 0)
        length = op.get("length", len(file_bytes))
        chunk = file_bytes[offset:offset + length]
        req = urllib.request.Request(url, data=chunk, method=method)
        for h in op.get("requestHeaders") or []:
            req.add_header(h["name"], h["value"])
        with urllib.request.urlopen(req) as resp:
            if resp.status >= 300:
                raise RuntimeError(f"upload chunk HTTP {resp.status}")
        print(f"    uploaded chunk offset={offset} length={length}")


def process_set(c, loc_id, display_type, files):
    print(f"\n== displayType {display_type}: {len(files)} file(s) ==")
    sets, st, raw = c.get_all(
        f"/v1/appStoreVersionLocalizations/{loc_id}/appScreenshotSets", params={"limit": 50})
    if st >= 300:
        report_errors(f"GET screenshot sets {display_type}", st, raw)
        return
    target = next((s for s in sets
                   if s["attributes"].get("screenshotDisplayType") == display_type), None)
    if target is None:
        body = {"data": {"type": "appScreenshotSets",
                         "attributes": {"screenshotDisplayType": display_type},
                         "relationships": {
                             "appStoreVersionLocalization": rel("appStoreVersionLocalizations", loc_id)}}}
        st, created = c.request("POST", "/v1/appScreenshotSets", body=body)
        if st not in (200, 201) or not created.get("data"):
            report_errors(f"POST screenshot set {display_type}", st, created)
            return
        target = created["data"]
        print(f"  created set id={target['id']}")
    else:
        print(f"  existing set id={target['id']}")
    set_id = target["id"]

    # replace semantics: delete existing screenshots in the set
    existing, st, raw = c.get_all(f"/v1/appScreenshotSets/{set_id}/appScreenshots",
                                  params={"limit": 50})
    if st >= 300:
        report_errors(f"GET screenshots in set {display_type}", st, raw)
        return
    for shot in existing:
        st_d, resp_d = c.request("DELETE", f"/v1/appScreenshots/{shot['id']}")
        print(f"  deleted existing screenshot id={shot['id']} (HTTP {st_d})")
        if st_d not in (200, 204):
            report_errors("DELETE existing screenshot", st_d, resp_d)

    for path in files:
        with open(path, "rb") as f:
            file_bytes = f.read()
        file_name = os.path.basename(path)
        checksum = hashlib.md5(file_bytes).hexdigest()
        print(f"  uploading {file_name} size={len(file_bytes)}")
        body = {"data": {"type": "appScreenshots",
                         "attributes": {"fileName": file_name, "fileSize": len(file_bytes)},
                         "relationships": {"appScreenshotSet": rel("appScreenshotSets", set_id)}}}
        st, created = c.request("POST", "/v1/appScreenshots", body=body)
        if st not in (200, 201) or not created.get("data"):
            report_errors(f"POST screenshot {file_name}", st, created)
            continue
        shot = created["data"]
        ops = shot["attributes"].get("uploadOperations") or []
        try:
            upload_file(ops, file_bytes)
        except Exception as e:  # noqa: BLE001
            failures.append(f"upload {file_name}: {e}")
            print(f"  !! upload failed: {e}")
            continue
        body = {"data": {"type": "appScreenshots", "id": shot["id"],
                         "attributes": {"uploaded": True, "sourceFileChecksum": checksum}}}
        st, resp = c.request("PATCH", f"/v1/appScreenshots/{shot['id']}", body=body)
        if st != 200:
            report_errors(f"PATCH screenshot commit {file_name}", st, resp)
            continue
        print(f"  committed {file_name}")

    # verify the set contents
    shots, st, raw = c.get_all(f"/v1/appScreenshotSets/{set_id}/appScreenshots",
                               params={"limit": 50})
    if st == 200:
        print(f"  VERIFY set {display_type}: {len(shots)} screenshot(s)")
        for s in shots:
            a = s["attributes"]
            print(f"    - {a.get('fileName')} {a.get('imageWidth')}x{a.get('imageHeight')} "
                  f"assetState={a.get('assetState')}")
    else:
        report_errors(f"VERIFY set {display_type}", st, raw)


def main():
    if len(sys.argv) != 2:
        print("usage: asc_store_screenshots.py <root-dir>")
        return 2
    root = sys.argv[1]
    display_types = sorted(
        d for d in os.listdir(root) if os.path.isdir(os.path.join(root, d)))
    if not display_types:
        print("RESULT: FAILED no display-type directories found")
        return 1
    plan = {}
    for dt in display_types:
        files = sorted(
            os.path.join(root, dt, f)
            for f in os.listdir(os.path.join(root, dt))
            if f.lower().endswith(".png"))
        if not files:
            failures.append(f"{dt}: no PNG files")
            print(f"!! {dt}: no PNG files")
            continue
        plan[dt] = files
        print(f"{dt}: {[os.path.basename(f) for f in files]}")

    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "appStoreVersionLocalizations"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    version = next((v for v in versions
                    if v["attributes"].get("appStoreState") == "PREPARE_FOR_SUBMISSION"), None)
    if version is None:
        print("RESULT: FAILED no editable appStoreVersion")
        return 1
    print(f"version id={version['id']} versionString={version['attributes'].get('versionString')}")
    loc = None
    for d in ((version.get("relationships") or {}).get("appStoreVersionLocalizations") or {}).get("data") or []:
        cand = included.get(("appStoreVersionLocalizations", d["id"]))
        if cand and cand["attributes"].get("locale") == LOCALE:
            loc = cand
    if loc is None:
        print(f"RESULT: FAILED no {LOCALE} appStoreVersionLocalization")
        return 1
    print(f"localization id={loc['id']} locale={LOCALE}")

    for dt, files in plan.items():
        process_set(c, loc["id"], dt, files)

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: store screenshots upload finished WITH FAILURES")
        return 1
    print("RESULT: store screenshots upload done")
    return 0


if __name__ == "__main__":
    sys.exit(main())

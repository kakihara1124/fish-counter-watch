#!/usr/bin/env python3
"""Upload the subscription review screenshot (paywall / plan screen) to both
subscriptions of Fish Counter Watch via the App Store Connect API.

Usage: python3 scripts/asc_review_screenshot.py <path-to-png>

For each subscription (pro.yearly / standard.yearly):
  - delete the existing review screenshot if any (replace semantics)
  - create subscriptionAppStoreReviewScreenshot (fileName/fileSize)
  - PUT the file using the returned uploadOperations
  - PATCH uploaded=true with the MD5 source file checksum
  - verify by re-reading the screenshot and the subscription state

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
PRODUCT_IDS = [
    "com.kakihara1124.fishcounterwatch.pro.yearly",
    "com.kakihara1124.fishcounterwatch.standard.yearly",
]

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


def process_subscription(c, sub, file_name, file_bytes, checksum):
    sub_id = sub["id"]
    pid = sub["attributes"].get("productId")
    print(f"Subscription {pid} id={sub_id} state={sub['attributes'].get('state')}")

    st, existing = c.request("GET", f"/v1/subscriptions/{sub_id}/appStoreReviewScreenshot")
    if st == 200 and existing.get("data"):
        old_id = existing["data"]["id"]
        st_d, resp_d = c.request("DELETE", f"/v1/subscriptionAppStoreReviewScreenshots/{old_id}")
        print(f"  deleted existing review screenshot id={old_id} (HTTP {st_d})")
        if st_d not in (200, 204):
            report_errors("DELETE existing review screenshot", st_d, resp_d)
            return

    body = {"data": {"type": "subscriptionAppStoreReviewScreenshots",
                     "attributes": {"fileName": file_name, "fileSize": len(file_bytes)},
                     "relationships": {"subscription": rel("subscriptions", sub_id)}}}
    st, created = c.request("POST", "/v1/subscriptionAppStoreReviewScreenshots", body=body)
    if st not in (200, 201) or not created.get("data"):
        report_errors(f"POST review screenshot {pid}", st, created)
        return
    shot = created["data"]
    shot_id = shot["id"]
    ops = shot["attributes"].get("uploadOperations") or []
    print(f"  created review screenshot id={shot_id} uploadOperations={len(ops)}")
    try:
        upload_file(ops, file_bytes)
    except Exception as e:  # noqa: BLE001
        failures.append(f"upload {pid}: {e}")
        print(f"  !! upload failed: {e}")
        return

    body = {"data": {"type": "subscriptionAppStoreReviewScreenshots", "id": shot_id,
                     "attributes": {"uploaded": True, "sourceFileChecksum": checksum}}}
    st, resp = c.request("PATCH", f"/v1/subscriptionAppStoreReviewScreenshots/{shot_id}", body=body)
    if st != 200:
        report_errors(f"PATCH review screenshot commit {pid}", st, resp)
        return
    print(f"  committed upload for {pid}")

    st, verify = c.request("GET", f"/v1/subscriptions/{sub_id}/appStoreReviewScreenshot")
    if st == 200 and verify.get("data"):
        a = verify["data"]["attributes"]
        print(f"  VERIFY {pid}: fileName={a.get('fileName')} fileSize={a.get('fileSize')} "
              f"assetState={a.get('assetState')} width={a.get('imageWidth')} height={a.get('imageHeight')}")
    else:
        report_errors(f"VERIFY review screenshot {pid}", st, verify)


def main():
    if len(sys.argv) != 2:
        print("usage: asc_review_screenshot.py <png-path>")
        return 2
    path = sys.argv[1]
    with open(path, "rb") as f:
        file_bytes = f.read()
    file_name = os.path.basename(path)
    checksum = hashlib.md5(file_bytes).hexdigest()
    print(f"File: {file_name} size={len(file_bytes)} md5={checksum}")

    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]

    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    subs_by_pid = {}
    for g in groups:
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions", params={"limit": 50})
        for s in subs:
            subs_by_pid[s["attributes"].get("productId")] = s

    for pid in PRODUCT_IDS:
        sub = subs_by_pid.get(pid)
        if sub is None:
            failures.append(f"subscription not found: {pid}")
            print(f"  !! subscription not found: {pid}")
            continue
        process_subscription(c, sub, file_name, file_bytes, checksum)

    # final states
    for pid in PRODUCT_IDS:
        sub = subs_by_pid.get(pid)
        if sub:
            st, fresh = c.request("GET", f"/v1/subscriptions/{sub['id']}")
            if st == 200 and fresh.get("data"):
                print(f"FINAL state {pid}: {fresh['data']['attributes'].get('state')}")

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: review screenshot upload finished WITH FAILURES")
        return 1
    print("RESULT: review screenshot upload done")
    return 0


if __name__ == "__main__":
    sys.exit(main())

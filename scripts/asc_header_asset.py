#!/usr/bin/env python3
"""Upload the App Store creative-asset header (案A) to the Asset Library
and submit it for standalone review.

Flow (App Asset Library API, creative assets launched 2026-10):
  1. Read-only diagnostics: app, version states (NEVER written to),
     asset-library reference data.
  2. GET the app's asset library.
  3. Reserve an appAssetLibraryImages resource (category CREATIVE_ASSETS;
     do NOT send specId - Apple derives the placement from pixel size).
  4. PUT the file bytes to the returned uploadOperations URLs
     (no Authorization header; only the headers Apple lists).
  5. PATCH the image with uploaded=true (NO sourceFileChecksum -
     this resource rejects it).
  6. Poll until processing finishes (state PREPARE_FOR_SUBMISSION).
  7. Create (or reuse a draft) reviewSubmission, add ONE item whose
     relationship key is `appAssetLibraryImage`, PATCH submitted=true.
  8. Verify: submission state + image state.

The app version itself is in review (WAITING_FOR_REVIEW) and is not
touched in any way; creative assets are reviewed as their own
submission. Placement (appAssetLibraryPlacements) is only possible
after the asset is APPROVED, so it is intentionally NOT done here.

Idempotent: an already-uploaded image with the same file name is
reused; if the image is already an item of a WAITING_FOR_REVIEW /
IN_REVIEW submission, the current states are reported and nothing
is changed.

Auth: ES256 JWT, same method as scripts/asc_submit.py.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
Asset file: scripts/assets/store-header-a.png (3840x1646 PNG, no alpha)
"""
import base64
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
ASSET_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                          "assets", "store-header-a.png")
FILE_NAME = "store-header-a.png"
CATEGORY = "CREATIVE_ASSETS"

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
                parsed = {"raw": raw[:2000]}
            return e.code, parsed

    def get_all(self, path, params=None):
        items, url_params = [], dict(params or {})
        raw_last = {}
        while True:
            status, data = self.request("GET", path, params=url_params)
            if status >= 300 or data.get("errors"):
                return items, status, data
            raw_last = data
            items.extend(data.get("data", []))
            nxt = (data.get("links") or {}).get("next")
            if not nxt:
                return items, status, raw_last
            parsed = urllib.parse.urlparse(nxt)
            path = parsed.path
            url_params = dict(urllib.parse.parse_qsl(parsed.query))


def report_errors(label, status, data):
    errs = data.get("errors") or []
    if not errs:
        msg = f"{label}: HTTP {status} (no error details)"
        print(f"  !! {msg}")
        failures.append(msg)
    for e in errs:
        msg = f"{label}: HTTP {status} code={e.get('code')} title={e.get('title')} detail={e.get('detail')}"
        print(f"  !! {msg}")
        failures.append(msg)
    print(f"  !! {label} FULL BODY: {json.dumps(data, ensure_ascii=False)[:6000]}")


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def image_state(img):
    a = (img or {}).get("attributes") or {}
    return a.get("assetState") or a.get("state")


def put_upload(op, blob):
    """PUT one upload operation chunk. No bearer token is sent."""
    offset = op.get("offset") or 0
    length = op.get("length") or len(blob)
    chunk = blob[offset:offset + length]
    req = urllib.request.Request(op["url"], data=chunk, method=op.get("method", "PUT"))
    for h in op.get("requestHeaders") or []:
        req.add_header(h["name"], h["value"])
    with urllib.request.urlopen(req) as resp:
        return resp.status


def main():
    if not os.path.exists(ASSET_PATH):
        print(f"RESULT: FAILED asset file not found: {ASSET_PATH}")
        return 1
    blob = open(ASSET_PATH, "rb").read()
    print(f"asset file: {ASSET_PATH} size={len(blob)} bytes")

    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    # ---- read-only diagnostics (version is NEVER written to) ----
    versions, st, _ = c.get_all(f"/v1/apps/{app_id}/appStoreVersions", params={"limit": 50})
    for v in versions:
        print(f"version {v['attributes'].get('versionString')} "
              f"state={v['attributes'].get('appStoreState')} (read-only, untouched)")

    st, ref = c.request("GET", "/v1/appAssetLibraryRefData")
    if st == 200:
        print(f"refData: {json.dumps(ref.get('data'), ensure_ascii=False)[:2500]}")
    else:
        print(f"refData GET HTTP {st} (diagnostic only, continuing)")

    # ---- asset library ----
    st, lib = c.request("GET", f"/v1/apps/{app_id}/assetLibrary")
    if st != 200 or not lib.get("data"):
        report_errors("GET assetLibrary", st, lib)
        return 1
    lib_id = lib["data"]["id"]
    lib_type = lib["data"]["type"]
    print(f"assetLibrary id={lib_id} type={lib_type}")

    # ---- reuse an existing upload with the same file name, if any ----
    image = None
    list_attempts = [
        (f"/v1/appAssetLibraries/{lib_id}/appAssetLibraryImages", {"limit": 200}),
        (f"/v1/appAssetLibraries/{lib_id}/images", {"limit": 200}),
        ("/v1/appAssetLibraryImages", {"filter[assetLibrary]": lib_id, "limit": 200}),
    ]
    for path, prm in list_attempts:
        items, st2, _raw = c.get_all(path, params=prm)
        if st2 == 200:
            for it in items:
                if (it.get("attributes") or {}).get("fileName") == FILE_NAME:
                    image = it
                    print(f"existing image found via {path}: id={it['id']} "
                          f"state={image_state(it)}")
            break
        else:
            print(f"list images via {path}: HTTP {st2} (trying next)")

    # ---- reserve + upload ----
    if image is None:
        body = {"data": {"type": "appAssetLibraryImages",
                         "attributes": {"fileName": FILE_NAME,
                                        "fileSize": len(blob),
                                        "category": CATEGORY},
                         "relationships": {"assetLibrary": rel(lib_type, lib_id)}}}
        st, resp = c.request("POST", "/v1/appAssetLibraryImages", body=body)
        if st != 201 or not resp.get("data"):
            report_errors("POST appAssetLibraryImages (reserve)", st, resp)
            return 1
        image = resp["data"]
        ops = (image.get("attributes") or {}).get("uploadOperations") or []
        print(f"reserved image id={image['id']} uploadOperations={len(ops)}")
        if not ops:
            report_errors("reserve returned no uploadOperations", st, resp)
            return 1
        for i, op in enumerate(ops):
            code = put_upload(op, blob)
            print(f"upload op {i}: HTTP {code} offset={op.get('offset')} length={op.get('length')}")
            if code >= 300:
                print("RESULT: FAILED during byte upload")
                return 1
        body = {"data": {"type": "appAssetLibraryImages", "id": image["id"],
                         "attributes": {"uploaded": True}}}
        st, resp = c.request("PATCH", f"/v1/appAssetLibraryImages/{image['id']}", body=body)
        if st != 200 or not resp.get("data"):
            report_errors("PATCH appAssetLibraryImages uploaded=true", st, resp)
            return 1
        image = resp["data"]
        print(f"upload committed: state={image_state(image)}")

    image_id = image["id"]

    # ---- wait for processing ----
    deadline = time.time() + 600
    state = image_state(image)
    while state != "PREPARE_FOR_SUBMISSION":
        if state and any(bad in str(state) for bad in ("ERROR", "FAIL", "REJECT", "WARNING")):
            print(f"RESULT: FAILED image processing state={state}")
            print(f"image attrs: {json.dumps(image.get('attributes'), ensure_ascii=False)[:2000]}")
            return 1
        if time.time() > deadline:
            print(f"RESULT: FAILED image processing timeout, last state={state}")
            return 1
        time.sleep(10)
        st, chk = c.request("GET", f"/v1/appAssetLibraryImages/{image_id}")
        if st == 200 and chk.get("data"):
            image = chk["data"]
            state = image_state(image)
            print(f"poll image: state={state}")
        else:
            report_errors("GET appAssetLibraryImages (poll)", st, chk)
            return 1
    print(f"image ready: id={image_id} state={state} "
          f"attrs={json.dumps(image.get('attributes'), ensure_ascii=False)[:800]}")

    # ---- review submission (asset-only; separate from the app's) ----
    subs_list, st, raw_s = c.get_all(f"/v1/apps/{app_id}/reviewSubmissions", params={"limit": 50})
    if st >= 300:
        report_errors("GET reviewSubmissions", st, raw_s)
        return 1
    active = None
    for rs in subs_list:
        rstate = rs["attributes"].get("state")
        items, ist, _ = c.get_all(f"/v1/reviewSubmissions/{rs['id']}/items", params={"limit": 200})
        targets = set()
        for it in items:
            for _k, r in (it.get("relationships") or {}).items():
                d = (r or {}).get("data")
                if d:
                    targets.add((d.get("type"), d.get("id")))
        has_image = ("appAssetLibraryImages", image_id) in targets
        print(f"reviewSubmission id={rs['id']} state={rstate} containsHeaderImage={has_image}")
        if has_image and rstate in ("WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETE"):
            print(f"RESULT: header image already submitted (submission {rs['id']}, state={rstate})")
            return 0
        if has_image and active is None and rstate in ("READY_FOR_REVIEW", "UNRESOLVED_ISSUES"):
            active = rs
        if active is None and rstate in ("READY_FOR_REVIEW", "UNRESOLVED_ISSUES"):
            active = rs  # reuse an existing draft if there is one
    if active is None:
        body = {"data": {"type": "reviewSubmissions",
                         "attributes": {"platform": "IOS"},
                         "relationships": {"app": rel("apps", app_id)}}}
        st, resp = c.request("POST", "/v1/reviewSubmissions", body=body)
        if st == 201 and resp.get("data"):
            active = resp["data"]
            print(f"created reviewSubmission id={active['id']} state={active['attributes'].get('state')}")
        else:
            report_errors("POST reviewSubmissions", st, resp)
            return 1
    rsid = active["id"]

    # ---- add the image item (skip if already present) ----
    items, st, _ = c.get_all(f"/v1/reviewSubmissions/{rsid}/items", params={"limit": 200})
    present = False
    for it in items:
        for _k, r in (it.get("relationships") or {}).items():
            d = (r or {}).get("data")
            if d and d.get("id") == image_id:
                present = True
    if present:
        print("item already present in submission")
    else:
        body = {"data": {"type": "reviewSubmissionItems",
                         "relationships": {
                             "reviewSubmission": rel("reviewSubmissions", rsid),
                             "appAssetLibraryImage": rel("appAssetLibraryImages", image_id)}}}
        st, resp = c.request("POST", "/v1/reviewSubmissionItems", body=body)
        already = any("was already added" in (e.get("title") or "")
                      for e in (resp.get("errors") or []))
        if st == 201 and resp.get("data"):
            print(f"added item id={resp['data']['id']} state={resp['data']['attributes'].get('state')}")
        elif already:
            print("item already present (per API 409)")
        else:
            report_errors("POST reviewSubmissionItems (appAssetLibraryImage)", st, resp)
            return 1

    # ---- submit ----
    body = {"data": {"type": "reviewSubmissions", "id": rsid,
                     "attributes": {"submitted": True}}}
    st, resp = c.request("PATCH", f"/v1/reviewSubmissions/{rsid}", body=body)
    if st == 200 and resp.get("data"):
        ra = resp["data"]["attributes"]
        print(f"SUBMITTED: state={ra.get('state')} submittedDate={ra.get('submittedDate')}")
    else:
        report_errors("PATCH reviewSubmissions submitted=true", st, resp)
        return 1

    # ---- verify ----
    time.sleep(10)
    st, chk = c.request("GET", f"/v1/reviewSubmissions/{rsid}")
    if st == 200 and chk.get("data"):
        ca = chk["data"]["attributes"]
        print(f"VERIFY reviewSubmission: state={ca.get('state')} submittedDate={ca.get('submittedDate')}")
    else:
        report_errors("VERIFY reviewSubmission", st, chk)
    st, ichk = c.request("GET", f"/v1/appAssetLibraryImages/{image_id}")
    if st == 200 and ichk.get("data"):
        print(f"VERIFY image: state={image_state(ichk['data'])}")
    else:
        report_errors("VERIFY image", st, ichk)
    versions, st, _ = c.get_all(f"/v1/apps/{app_id}/appStoreVersions", params={"limit": 50})
    for v in versions:
        print(f"VERIFY version (untouched): {v['attributes'].get('versionString')} "
              f"state={v['attributes'].get('appStoreState')}")

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: header asset submission finished WITH FAILURES")
        return 1
    print("RESULT: header asset submitted and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())

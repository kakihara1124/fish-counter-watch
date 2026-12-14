#!/usr/bin/env python3
"""Set the app's contentRightsDeclaration to USES_THIRD_PARTY_CONTENT.

The app displays Japan Meteorological Agency (JMA) tide data with source
attribution. The account holder decided the declaration:
  "Uses third-party content (JMA tide data, shown with attribution);
   all necessary rights are secured."
and authorized setting it via the API (the mobile ASC web UI did not
expose the field in a findable place).

Steps:
  1. Find the app by bundle id.
  2. Read the app resource and print the current contentRightsDeclaration.
  3. PATCH the app resource's contentRightsDeclaration to
     USES_THIRD_PARTY_CONTENT.
     (The attribute lives on `apps`, not `appInfos`: appInfos exposes it
     read-only, and PATCHing it there returns ENTITY_ERROR.ATTRIBUTE.
     UNKNOWN. The submission gate error also pointed at /v1/apps/{id}.)
  4. Re-fetch and verify the value stuck.

Idempotent: if the value is already set, nothing is changed.

Auth: ES256 JWT, same method as scripts/asc_submit.py.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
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
VALUE = "USES_THIRD_PARTY_CONTENT"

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
    print(f"  !! {label} FULL BODY: {json.dumps(data, ensure_ascii=False)[:8000]}")


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app = data["data"][0]
    app_id = app["id"]
    print(f"App id={app_id}")
    print(f"contentRightsDeclaration(before)={app['attributes'].get('contentRightsDeclaration')!r}")

    if app["attributes"].get("contentRightsDeclaration") == VALUE:
        print(f"already {VALUE}, skipping PATCH")
    else:
        body = {"data": {"type": "apps", "id": app_id,
                         "attributes": {"contentRightsDeclaration": VALUE}}}
        st, resp = c.request("PATCH", f"/v1/apps/{app_id}", body=body)
        if st == 200 and resp.get("data"):
            print(f"PATCH app OK -> "
                  f"{resp['data']['attributes'].get('contentRightsDeclaration')!r}")
        else:
            report_errors("PATCH app", st, resp)

    if failures:
        print("RESULT: FAILED")
        return 1

    # ---- verify (app resource + appInfo read-back) ----
    status, data = c.request("GET", f"/v1/apps/{app_id}")
    if status >= 300 or data.get("errors") or not data.get("data"):
        report_errors("VERIFY GET app", status, data)
        return 1
    v = data["data"]["attributes"].get("contentRightsDeclaration")
    print(f"VERIFY app contentRightsDeclaration={v!r}")
    if v != VALUE:
        print("RESULT: FAILED verification (value not set)")
        return 1
    status, data = c.request("GET", f"/v1/apps/{app_id}/appInfos", params={"limit": 10})
    if status == 200 and data.get("data"):
        for info in data["data"]:
            print(f"VERIFY appInfo id={info['id']} "
                  f"contentRightsDeclaration={info['attributes'].get('contentRightsDeclaration')!r}")
    print("RESULT: contentRightsDeclaration set and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())

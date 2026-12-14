#!/usr/bin/env python3
"""Ensure version 1.0's releaseType is AFTER_APPROVAL (automatic release).

The account holder decided (2026-12-14): "公開は自動でいい" — release
automatically after App Review approval. Version 1.0 (build 127) is
WAITING_FOR_REVIEW.

Steps:
  1. Find the app by bundle id.
  2. Find the iOS appStoreVersion with versionString "1.0" and print its
     appStoreState and releaseType.
  3. If releaseType is not AFTER_APPROVAL, PATCH it to AFTER_APPROVAL.
  4. Re-fetch and verify (retry a few times; ASC read-back can lag,
     as observed with contentRightsDeclaration).

Idempotent: if the value is already AFTER_APPROVAL, nothing is changed.

Auth: ES256 JWT, same method as scripts/asc_content_rights.py.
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
VERSION_STRING = "1.0"
VALUE = "AFTER_APPROVAL"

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


def get_version(c, app_id):
    status, data = c.request(
        "GET", f"/v1/apps/{app_id}/appStoreVersions",
        params={"filter[platform]": "IOS", "limit": 50})
    if data.get("errors") or not data.get("data"):
        report_errors("GET appStoreVersions", status, data)
        return None
    for v in data["data"]:
        if v["attributes"].get("versionString") == VERSION_STRING:
            return v
    print(f"  !! version {VERSION_STRING} not found among "
          f"{[v['attributes'].get('versionString') for v in data['data']]}")
    failures.append("version not found")
    return None


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    ver = get_version(c, app_id)
    if ver is None:
        print("RESULT: FAILED")
        return 1
    ver_id = ver["id"]
    attrs = ver["attributes"]
    print(f"Version id={ver_id} versionString={attrs.get('versionString')!r} "
          f"appStoreState={attrs.get('appStoreState')!r} "
          f"releaseType(before)={attrs.get('releaseType')!r}")

    changed = False
    if attrs.get("releaseType") == VALUE:
        print(f"already {VALUE}, skipping PATCH")
    else:
        body = {"data": {"type": "appStoreVersions", "id": ver_id,
                         "attributes": {"releaseType": VALUE}}}
        st, resp = c.request("PATCH", f"/v1/appStoreVersions/{ver_id}", body=body)
        if st == 200 and resp.get("data"):
            changed = True
            print(f"PATCH version OK -> releaseType="
                  f"{resp['data']['attributes'].get('releaseType')!r} "
                  f"appStoreState={resp['data']['attributes'].get('appStoreState')!r}")
        else:
            report_errors("PATCH appStoreVersion", st, resp)

    if failures:
        print("RESULT: FAILED")
        return 1

    # ---- verify with retries (ASC read-back can lag) ----
    for attempt in range(6):
        if attempt:
            time.sleep(20)
        status, data = c.request("GET", f"/v1/appStoreVersions/{ver_id}")
        if status >= 300 or data.get("errors") or not data.get("data"):
            report_errors("VERIFY GET version", status, data)
            return 1
        a = data["data"]["attributes"]
        print(f"VERIFY attempt={attempt + 1} releaseType={a.get('releaseType')!r} "
              f"appStoreState={a.get('appStoreState')!r}")
        if a.get("releaseType") == VALUE:
            print(f"RESULT: releaseType verified {VALUE} "
                  f"(changed={changed})")
            return 0
    print("RESULT: FAILED verification (value not set after retries)")
    return 1


if __name__ == "__main__":
    sys.exit(main())

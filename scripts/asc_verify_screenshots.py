#!/usr/bin/env python3
"""Read-only verification of storefront screenshot sets for Fish Counter Watch.

Prints, for the editable version's ja localization, every screenshot set and
each screenshot's fileName, dimensions and assetDeliveryState.
GET only; no writes.
Auth: ES256 JWT, same method as scripts/asc_subscriptions.py.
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
LOCALE = "ja"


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
    return signing_input.decode() + "." + b64url(vals[0] + vals[1])


class Client:
    def __init__(self, token):
        self.token = token

    def request(self, method, path, params=None):
        url = BASE + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        req = urllib.request.Request(url, method=method)
        req.add_header("Authorization", f"Bearer {self.token}")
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


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)
    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        print(f"GET apps failed HTTP {status}")
        return 1
    app_id = data["data"][0]["id"]
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "appStoreVersionLocalizations,build"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    version = next((v for v in versions
                    if v["attributes"].get("appStoreState") == "PREPARE_FOR_SUBMISSION"), None)
    if version is None:
        print("no editable version")
        return 1
    va = version["attributes"]
    brel = ((version.get("relationships") or {}).get("build") or {}).get("data") or {}
    build = included.get(("builds", brel.get("id")), {})
    print(f"version 1.0 state={va.get('appStoreState')} copyright={va.get('copyright')!r} "
          f"attachedBuild={build.get('attributes', {}).get('version')}")
    loc = None
    for d in ((version.get("relationships") or {}).get("appStoreVersionLocalizations") or {}).get("data") or []:
        cand = included.get(("appStoreVersionLocalizations", d["id"]))
        if cand and cand["attributes"].get("locale") == LOCALE:
            loc = cand
    if loc is None:
        print("no ja localization")
        return 1
    sets, st, _ = c.get_all(f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets",
                            params={"limit": 50})
    print(f"screenshot sets: {len(sets)} (GET HTTP {st})")
    bad = 0
    for s in sets:
        dt = s["attributes"].get("screenshotDisplayType")
        shots, sst, _ = c.get_all(f"/v1/appScreenshotSets/{s['id']}/appScreenshots",
                                   params={"limit": 50})
        print(f"  {dt}: {len(shots)} screenshot(s)")
        for shot in shots:
            a = shot["attributes"]
            img = a.get("imageAsset") or {}
            ads = a.get("assetDeliveryState") or {}
            state = ads.get("state")
            if state != "COMPLETE":
                bad += 1
            print(f"    - {a.get('fileName')} {img.get('width')}x{img.get('height')} "
                  f"deliveryState={state} errors={ads.get('errors')}")
    print(f"RESULT: verify done, non-COMPLETE assets: {bad}")
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())

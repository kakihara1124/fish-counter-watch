#!/usr/bin/env python3
"""Fix Guideline 3.1.2 rejection: add the standard Apple EULA link to the
app description of every version localization.

Rejection (2026-12-15, Resolution Center): the submission offers
auto-renewable subscriptions but the App Description on the product page
has no functional link to the Terms of Use (EULA). Apple's instruction:
when using the standard Apple EULA, include a link to the Terms of Use in
the App Description for every localization.

This script:
  1. Finds the editable/rejected v1.0 version and ALL of its
     appStoreVersionLocalizations.
  2. For each localization whose description lacks the standard EULA URL,
     appends one new line:
         利用規約（EULA）: https://www.apple.com/legal/internet-services/itunes/dev/stdeula
     The existing description body is NOT otherwise modified.
  3. Re-fetches each localization and verifies the URL is present and the
     description is within the 4000-char limit.
  4. Read-only probe of the two subscriptions' localizations: prints each
     description and whether it mentions terms / privacy / any URL.
     Subscriptions are NOT modified by this script.

Idempotent: a localization already containing the EULA URL is skipped.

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
EULA_URL = "https://www.apple.com/legal/internet-services/itunes/dev/stdeula"
EULA_LINE = f"利用規約（EULA）: {EULA_URL}"
DESC_LIMIT = 4000
SUB_PRODUCT_IDS = [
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
        return
    for e in errs:
        msg = f"{label}: HTTP {status} code={e.get('code')} title={e.get('title')} detail={e.get('detail')}"
        print(f"  !! {msg}")
        failures.append(msg)
    print(f"  !! {label} FULL BODY: {json.dumps(data, ensure_ascii=False)[:4000]}")


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    # ---- version 1.0 (currently REJECTED / editable) ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50})
    if st >= 300:
        report_errors("GET appStoreVersions", st, raw)
        return 1
    version = None
    for v in versions:
        va = v["attributes"]
        print(f"version {va.get('versionString')} state={va.get('appStoreState')} id={v['id']}")
        if va.get("versionString") == "1.0":
            version = v
    if version is None:
        print("RESULT: FAILED version 1.0 not found")
        return 1
    vid = version["id"]

    # ---- localizations: append EULA line where missing ----
    locs, st, raw = c.get_all(f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations",
                              params={"limit": 50})
    if st >= 300:
        report_errors("GET appStoreVersionLocalizations", st, raw)
        return 1
    print(f"localizations found: {len(locs)}")
    changed = []
    for loc in locs:
        la = loc["attributes"]
        locale = la.get("locale")
        desc = la.get("description") or ""
        print(f"[{locale}] description length={len(desc)} hasEulaUrl={EULA_URL in desc}")
        if EULA_URL in desc:
            print(f"[{locale}] already contains EULA link; skipped")
            continue
        new_desc = desc.rstrip("\n") + "\n\n" + EULA_LINE
        print(f"[{locale}] new length={len(new_desc)} / {DESC_LIMIT}")
        if len(new_desc) > DESC_LIMIT:
            msg = f"[{locale}] description would exceed {DESC_LIMIT} chars"
            print(f"  !! {msg}")
            failures.append(msg)
            continue
        body = {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"],
                         "attributes": {"description": new_desc}}}
        st2, resp = c.request("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}", body=body)
        if st2 == 200 and resp.get("data"):
            print(f"[{locale}] PATCHED description (EULA line appended)")
            changed.append(loc["id"])
        else:
            report_errors(f"PATCH appStoreVersionLocalization {locale}", st2, resp)
    if failures:
        print("RESULT: FAILED while patching descriptions")
        return 1

    # ---- verify by re-fetch ----
    print("---- VERIFY descriptions ----")
    locs2, st, raw = c.get_all(f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations",
                               params={"limit": 50})
    if st >= 300:
        report_errors("VERIFY GET appStoreVersionLocalizations", st, raw)
        return 1
    for loc in locs2:
        la = loc["attributes"]
        desc = la.get("description") or ""
        ok_url = EULA_URL in desc
        ok_len = len(desc) <= DESC_LIMIT
        print(f"VERIFY [{la.get('locale')}] length={len(desc)} eulaUrlPresent={ok_url} withinLimit={ok_len}")
        if not (ok_url and ok_len):
            msg = f"VERIFY failed for locale {la.get('locale')}"
            print(f"  !! {msg}")
            failures.append(msg)
        tail = desc[-160:].replace("\n", "\\n")
        print(f"  tail: ...{tail}")

    # ---- read-only probe: subscription localizations ----
    print("---- SUBSCRIPTION LOCALIZATION PROBE (read-only) ----")
    groups, st, raw = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    if st >= 300:
        report_errors("GET subscriptionGroups", st, raw)
    for g in groups:
        subs, st, raw = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions",
                                  params={"limit": 50})
        for s in subs:
            pid = s["attributes"].get("productId")
            if pid not in SUB_PRODUCT_IDS:
                continue
            slocs, st2, sraw = c.get_all(f"/v1/subscriptions/{s['id']}/subscriptionLocalizations",
                                         params={"limit": 50})
            if st2 >= 300:
                print(f"sub {pid}: GET subscriptionLocalizations HTTP {st2} (endpoint variant may differ)")
                # fallback: via subscription versions
                svers, _, _ = c.get_all(f"/v1/subscriptions/{s['id']}/versions", params={"limit": 50})
                for sv in svers:
                    vlocs, st3, _ = c.get_all(f"/v1/subscriptionVersions/{sv['id']}/localizations",
                                              params={"limit": 50})
                    if st3 >= 300:
                        print(f"sub {pid}: GET subscriptionVersion localizations HTTP {st3}")
                        continue
                    slocs = vlocs
                    break
            for sl in slocs:
                sa = sl["attributes"]
                sdesc = sa.get("description") or ""
                print(f"sub {pid} [{sa.get('locale')}] name={sa.get('name')!r} "
                      f"descLength={len(sdesc)}")
                print(f"  desc: {sdesc!r}")
                print(f"  mentions: 利用規約={'利用規約' in sdesc} EULA={'EULA' in sdesc} "
                      f"プライバシー={'プライバシー' in sdesc} url={'http' in sdesc}")

    print("---- SUMMARY ----")
    print(f"descriptions patched: {len(changed)}")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: EULA fix finished WITH FAILURES")
        return 1
    print("RESULT: EULA link verified in all localizations")
    return 0


if __name__ == "__main__":
    sys.exit(main())

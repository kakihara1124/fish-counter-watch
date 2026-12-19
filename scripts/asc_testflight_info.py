#!/usr/bin/env python3
"""Inspect / fix TestFlight test information for Fish Counter Watch.

Context: ASC (mobile) TestFlight section shows a warning
"テスト情報を追加" (add test information). This is TestFlight-only
metadata, unrelated to the App Store review submission. This script:
  - inspect mode (default, read-only): dumps app-level beta info
    (betaAppLocalizations, betaAppReviewDetail) and the target build's
    betaBuildLocalizations, marking empty/missing fields.
  - fix mode (--fix): fills ONLY empty/missing TestFlight fields:
      * betaAppLocalization (ja): betaAppDescription, feedbackEmail
      * betaAppReviewDetail: contact name/email (copied from the
        existing App Store review detail where available), notes,
        demoAccountRequired=false
      * betaBuildLocalization (ja) for the target build: whatsNew
    Existing non-empty values are never overwritten.

It NEVER touches appStoreVersions, reviewSubmissions, subscriptions or
any App Store metadata. GETs on the version's appStoreReviewDetail are
read-only and used only as the source of the owner's contact info.

Auth: ES256 JWT, same method as scripts/asc_inspect.py.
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
APP_ID_KNOWN = "6846042454"
TARGET_VERSION = "1.0 (127)"  # versionString (buildNumber)
TARGET_BUILD_NUMBER = "127"
LOCALE = "ja"
SUPPORT_EMAIL = "fishcounterwatch.support@gmail.com"

BETA_APP_DESCRIPTION = (
    "Fish Counter Watchは、Apple Watchで釣果を数えるカウンターアプリです。"
    "釣行の開始、魚が上がった瞬間のカウント、魚種の切り替え、釣行の終了まで、"
    "Watch側の基本操作を中心にご確認ください。"
    "iPhone側では履歴・分析・設定が確認できます。"
)
BETA_REVIEW_NOTES = (
    "No account or login is required. All features are available without "
    "sign-in. The app is operated mainly on Apple Watch: start a trip, "
    "tap to count each landed fish, switch species, and end the trip. "
    "Location permission is optional; all features work if it is denied."
)
BUILD_WHATS_NEW = (
    "釣行の開始から、魚が上がった瞬間のカウント、魚種の切り替え、釣行の終了までの"
    "基本操作をご確認ください。あわせて、履歴詳細のタイドグラフ表示"
    "（満潮・干潮ラベル、拡大表示、ピンチズーム）もご確認ください。"
)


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


def empty(v):
    return v is None or (isinstance(v, str) and v.strip() == "")


def dump_beta_app_localizations(c, app_id):
    locs, st, data = c.get_all(f"/v1/apps/{app_id}/betaAppLocalizations", params={"limit": 50})
    if st >= 300:
        print(f"GET betaAppLocalizations failed HTTP {st}: {json.dumps(data)[:400]}")
        return None, []
    print(f"--- betaAppLocalizations: {len(locs)} ---")
    missing = []
    ja = None
    for loc in locs:
        a = loc.get("attributes") or {}
        print(f"  id={loc['id']} locale={a.get('locale')}")
        for k in ("betaAppDescription", "feedbackEmail", "marketingUrl", "privacyPolicyUrl"):
            mark = "EMPTY" if empty(a.get(k)) else "set"
            print(f"    {k} = {a.get(k)!r} [{mark}]")
        if a.get("locale") == LOCALE:
            ja = loc
    if ja is None:
        missing.append("betaAppLocalization(ja) itself")
    else:
        a = ja.get("attributes") or {}
        for k in ("betaAppDescription", "feedbackEmail"):
            if empty(a.get(k)):
                missing.append(f"betaAppLocalization(ja).{k}")
    return ja, missing


def dump_beta_review_detail(c, app_id):
    st, data = c.request("GET", f"/v1/apps/{app_id}/betaAppReviewDetail")
    if st == 404 or not data.get("data"):
        print("--- betaAppReviewDetail: NOT PRESENT ---")
        return None, ["betaAppReviewDetail itself"]
    if st >= 300:
        print(f"GET betaAppReviewDetail failed HTTP {st}: {json.dumps(data)[:400]}")
        return None, ["betaAppReviewDetail (fetch error)"]
    d = data["data"]
    a = d.get("attributes") or {}
    print(f"--- betaAppReviewDetail id={d['id']} ---")
    missing = []
    for k in ("contactFirstName", "contactLastName", "contactPhone", "contactEmail",
              "demoAccountName", "demoAccountPassword", "demoAccountRequired", "notes"):
        mark = "EMPTY" if empty(a.get(k)) else "set"
        v = a.get(k)
        shown = v if k not in ("contactPhone",) else ("***" if v else v)
        print(f"    {k} = {shown!r} [{mark}]")
    for k in ("contactFirstName", "contactLastName", "contactEmail"):
        if empty(a.get(k)):
            missing.append(f"betaAppReviewDetail.{k}")
    if a.get("demoAccountRequired") is None:
        missing.append("betaAppReviewDetail.demoAccountRequired")
    return d, missing


def find_target_build(c, app_id):
    builds, st, data = c.get_all("/v1/builds", params={"filter[app]": app_id, "limit": 200})
    if st >= 300:
        print(f"GET builds failed HTTP {st}: {json.dumps(data)[:400]}")
        return None
    target = None
    for b in builds:
        a = b.get("attributes") or {}
        if a.get("version") == TARGET_BUILD_NUMBER:
            target = b
    if target is None:
        print(f"Target build {TARGET_BUILD_NUMBER} not found among {len(builds)} builds")
        return None
    a = target.get("attributes") or {}
    print(f"--- target build id={target['id']} version={a.get('version')} "
          f"processingState={a.get('processingState')} "
          f"usesNonExemptEncryption={a.get('usesNonExemptEncryption')} "
          f"expired={a.get('expired')} ---")
    return target


def dump_build_localizations(c, build_id):
    locs, st, data = c.get_all(f"/v1/builds/{build_id}/betaBuildLocalizations", params={"limit": 50})
    if st >= 300:
        print(f"GET betaBuildLocalizations failed HTTP {st}: {json.dumps(data)[:400]}")
        return None, ["betaBuildLocalizations (fetch error)"]
    print(f"--- betaBuildLocalizations (build {TARGET_BUILD_NUMBER}): {len(locs)} ---")
    missing = []
    ja = None
    for loc in locs:
        a = loc.get("attributes") or {}
        print(f"  id={loc['id']} locale={a.get('locale')} whatsNew={a.get('whatsNew')!r}")
        if a.get("locale") == LOCALE:
            ja = loc
    if ja is None:
        missing.append("betaBuildLocalization(ja) itself")
    elif empty((ja.get("attributes") or {}).get("whatsNew")):
        missing.append("betaBuildLocalization(ja).whatsNew")
    return ja, missing


def get_store_review_contact(c, app_id):
    """Read-only: copy contact info from the existing App Store review detail."""
    versions, st, _ = c.get_all(f"/v1/apps/{app_id}/appStoreVersions", params={"limit": 50})
    for v in versions:
        a = v.get("attributes") or {}
        if a.get("versionString") != "1.0":
            continue
        st2, data = c.request("GET", f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail")
        if st2 == 200 and data.get("data"):
            attrs = data["data"].get("attributes") or {}
            print("App Store review detail contact found (values not printed except names/email domain)")
            return attrs
        print(f"appStoreReviewDetail GET HTTP {st2}")
    return {}


def main():
    fix = "--fix" in sys.argv
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        print(f"GET apps failed HTTP {status}: {json.dumps(data)[:400]}")
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id} (expected {APP_ID_KNOWN})")

    ja_app_loc, miss1 = dump_beta_app_localizations(c, app_id)
    review_detail, miss2 = dump_beta_review_detail(c, app_id)
    build = find_target_build(c, app_id)
    ja_build_loc, miss3 = (None, ["build not found"]) if build is None else dump_build_localizations(c, build["id"])

    missing = miss1 + miss2 + miss3
    print(f"MISSING/EMPTY TestFlight fields: {missing}")
    if not missing:
        print("RESULT: all TestFlight test-information fields are filled; nothing to fix")
        return 0
    if not fix:
        print("RESULT: inspect only")
        return 0

    # ---------- fix: betaAppLocalization (ja) ----------
    if any(m.startswith("betaAppLocalization") for m in missing):
        if ja_app_loc is None:
            body = {"data": {"type": "betaAppLocalizations",
                             "attributes": {"locale": LOCALE,
                                            "betaAppDescription": BETA_APP_DESCRIPTION,
                                            "feedbackEmail": SUPPORT_EMAIL},
                             "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}}
            st, resp = c.request("POST", "/v1/betaAppLocalizations", body=body)
            print(f"POST betaAppLocalizations -> HTTP {st}")
            if st >= 300:
                print(json.dumps(resp, ensure_ascii=False)[:800])
                return 2
        else:
            attrs = ja_app_loc.get("attributes") or {}
            patch = {}
            if empty(attrs.get("betaAppDescription")):
                patch["betaAppDescription"] = BETA_APP_DESCRIPTION
            if empty(attrs.get("feedbackEmail")):
                patch["feedbackEmail"] = SUPPORT_EMAIL
            if patch:
                body = {"data": {"type": "betaAppLocalizations", "id": ja_app_loc["id"], "attributes": patch}}
                st, resp = c.request("PATCH", f"/v1/betaAppLocalizations/{ja_app_loc['id']}", body=body)
                print(f"PATCH betaAppLocalizations {list(patch)} -> HTTP {st}")
                if st >= 300:
                    print(json.dumps(resp, ensure_ascii=False)[:800])
                    return 2

    # ---------- fix: betaAppReviewDetail ----------
    if any(m.startswith("betaAppReviewDetail") for m in missing):
        contact = get_store_review_contact(c, app_id)
        first = contact.get("contactFirstName") or "TAKANORI"
        last = contact.get("contactLastName") or "KAKIHARA"
        email = contact.get("contactEmail") or SUPPORT_EMAIL
        phone = contact.get("contactPhone")
        if review_detail is None:
            attrs = {"contactFirstName": first, "contactLastName": last,
                     "contactEmail": email, "demoAccountRequired": False,
                     "notes": BETA_REVIEW_NOTES}
            if phone:
                attrs["contactPhone"] = phone
            body = {"data": {"type": "betaAppReviewDetails", "attributes": attrs,
                             "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}}
            st, resp = c.request("POST", "/v1/betaAppReviewDetails", body=body)
            print(f"POST betaAppReviewDetails -> HTTP {st}")
            if st >= 300:
                print(json.dumps(resp, ensure_ascii=False)[:800])
                return 2
        else:
            attrs = review_detail.get("attributes") or {}
            patch = {}
            if empty(attrs.get("contactFirstName")):
                patch["contactFirstName"] = first
            if empty(attrs.get("contactLastName")):
                patch["contactLastName"] = last
            if empty(attrs.get("contactEmail")):
                patch["contactEmail"] = email
            if empty(attrs.get("contactPhone")) and phone:
                patch["contactPhone"] = phone
            if attrs.get("demoAccountRequired") is None:
                patch["demoAccountRequired"] = False
            if empty(attrs.get("notes")):
                patch["notes"] = BETA_REVIEW_NOTES
            if patch:
                body = {"data": {"type": "betaAppReviewDetails", "id": review_detail["id"], "attributes": patch}}
                st, resp = c.request("PATCH", f"/v1/betaAppReviewDetails/{review_detail['id']}", body=body)
                print(f"PATCH betaAppReviewDetails {list(patch)} -> HTTP {st}")
                if st >= 300:
                    print(json.dumps(resp, ensure_ascii=False)[:800])
                    return 2

    # ---------- fix: betaBuildLocalization (ja) for build 127 ----------
    if build is not None and any(m.startswith("betaBuildLocalization") for m in missing):
        if ja_build_loc is None:
            body = {"data": {"type": "betaBuildLocalizations",
                             "attributes": {"locale": LOCALE, "whatsNew": BUILD_WHATS_NEW},
                             "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}}
            st, resp = c.request("POST", "/v1/betaBuildLocalizations", body=body)
            print(f"POST betaBuildLocalizations -> HTTP {st}")
            if st >= 300:
                print(json.dumps(resp, ensure_ascii=False)[:800])
                return 2
        else:
            body = {"data": {"type": "betaBuildLocalizations", "id": ja_build_loc["id"],
                             "attributes": {"whatsNew": BUILD_WHATS_NEW}}}
            st, resp = c.request("PATCH", f"/v1/betaBuildLocalizations/{ja_build_loc['id']}", body=body)
            print(f"PATCH betaBuildLocalizations whatsNew -> HTTP {st}")
            if st >= 300:
                print(json.dumps(resp, ensure_ascii=False)[:800])
                return 2

    # ---------- verify ----------
    print("=== VERIFY (re-fetch) ===")
    _, vmiss1 = dump_beta_app_localizations(c, app_id)
    _, vmiss2 = dump_beta_review_detail(c, app_id)
    _, vmiss3 = dump_build_localizations(c, build["id"]) if build else (None, ["build not found"])
    vmissing = vmiss1 + vmiss2 + vmiss3
    print(f"MISSING/EMPTY after fix: {vmissing}")
    if vmissing:
        print("RESULT: fix attempted but some fields still missing (see above)")
        return 1
    print("RESULT: TestFlight test information filled and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())

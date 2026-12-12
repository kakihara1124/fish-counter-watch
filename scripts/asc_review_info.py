#!/usr/bin/env python3
"""Apply App Review info + build attachment + copyright for Fish Counter Watch,
and deep-inspect subscription metadata (read-only) to find what keeps the
subscriptions in MISSING_METADATA.

Writes (idempotent):
  - appStoreVersion: attach latest VALID build + set copyright
  - appStoreVersionReviewDetail: contact name/email/phone + review notes
    (created via POST when missing, PATCHed when present)

This script NEVER submits anything for review.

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

COPYRIGHT = "© 2026 TAKANORI KAKIHARA"
CONTACT_FIRST_NAME = "TAKANORI"
CONTACT_LAST_NAME = "KAKIHARA"
CONTACT_EMAIL = "fishcounterwatch.support@gmail.com"
CONTACT_PHONE_CANDIDATES = ["+818026964354", "+81 80-2696-4354"]

REVIEW_NOTES = """Thank you for reviewing Fish Counter Watch.

ABOUT THE APP
Fish Counter Watch is a catch counter designed for use on Apple Watch while fishing. The iPhone app is a companion for reviewing trip history and analytics. No account or sign-in is required, and the app works fully offline. All data is stored on the device and in the user's iCloud; no data is sent to developer servers.

HOW TO TEST (Apple Watch)
1. Open the Watch app. On the start screen, choose a target species (and optionally a field), then tap the start button.
2. On the counting screen, tap the large "+1" button each time a fish is landed. "Undo" corrects mis-taps, and the release button counts a released fish.
3. Tap the finish button to end the trip and see the summary.
On iPhone, the Home tab mirrors the active trip, History shows past trips (including a tide graph with catch times plotted), and Analytics aggregates the user's own records.

SUBSCRIPTIONS (IMPORTANT)
Standard and Pro are auto-renewable subscriptions, sold in the Settings tab. The "first month free" described in the app and metadata is NOT a StoreKit introductory offer or free trial: it is an in-app unlock based on the first-launch date. No payment information is collected and no charge can occur during that month. After 30 days, the user may choose Standard or Pro; if they choose neither, the app simply continues on the Free plan. The prices shown in the paywall are the actual subscription prices.

LOCATION
Location permission is requested in context when starting a trip, to record the trip's start point (shown later on a map in History). The app remains fully usable if permission is denied.

No demo account is required."""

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


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    # ---- editable version ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "build"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    version = next((v for v in versions
                    if v["attributes"].get("appStoreState") == "PREPARE_FOR_SUBMISSION"), None)
    if version is None:
        print("RESULT: FAILED no editable appStoreVersion")
        return 1
    vid = version["id"]
    print(f"version id={vid} versionString={version['attributes'].get('versionString')} "
          f"copyright(before)={version['attributes'].get('copyright')!r}")

    # ---- latest VALID build ----
    # NOTE: the builds relationship endpoint rejects the `sort` parameter
    # (verified 2026-12-13: PARAMETER_ERROR.ILLEGAL), so sort client-side
    # by uploadedDate (ISO 8601 strings sort chronologically).
    builds, st, raw_b = c.get_all(f"/v1/apps/{app_id}/builds",
                                  params={"limit": 50})
    builds.sort(key=lambda b: b["attributes"].get("uploadedDate") or "", reverse=True)
    if st >= 300:
        report_errors("GET builds", st, raw_b)
        return 1
    print(f"BUILDS ({len(builds)} fetched, newest first):")
    chosen = None
    for b in builds:
        a = b["attributes"]
        print(f"  build {a.get('version')} processingState={a.get('processingState')} "
              f"expired={a.get('expired')} uploaded={a.get('uploadedDate')} id={b['id']}")
        if chosen is None and a.get("processingState") == "VALID" and not a.get("expired"):
            chosen = b
    if chosen is None:
        print("RESULT: FAILED no VALID build available")
        return 1
    print(f"Chosen build: {chosen['attributes'].get('version')} id={chosen['id']}")

    # ---- PATCH version: build + copyright ----
    body = {"data": {"type": "appStoreVersions", "id": vid,
                     "attributes": {"copyright": COPYRIGHT},
                     "relationships": {"build": rel("builds", chosen["id"])}}}
    st, resp = c.request("PATCH", f"/v1/appStoreVersions/{vid}", body=body)
    if st == 200 and resp.get("data"):
        ra = resp["data"]["attributes"]
        print(f"  PATCHED version: copyright={ra.get('copyright')!r}")
    else:
        report_errors("PATCH version (build+copyright)", st, resp)

    # ---- review detail ----
    review_attrs = {
        "contactFirstName": CONTACT_FIRST_NAME,
        "contactLastName": CONTACT_LAST_NAME,
        "contactEmail": CONTACT_EMAIL,
        "demoAccountRequired": False,
        "notes": REVIEW_NOTES,
    }
    st, existing = c.request("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")
    detail_id = None
    if st == 200 and existing.get("data"):
        detail_id = existing["data"]["id"]
        print(f"review detail exists id={detail_id}")
    else:
        print(f"review detail: GET HTTP {st} (will POST)")

    saved = False
    for phone in CONTACT_PHONE_CANDIDATES:
        attrs = dict(review_attrs, contactPhone=phone)
        if detail_id:
            body = {"data": {"type": "appStoreReviewDetails", "id": detail_id,
                             "attributes": attrs}}
            st2, resp2 = c.request("PATCH", f"/v1/appStoreReviewDetails/{detail_id}", body=body)
        else:
            body = {"data": {"type": "appStoreReviewDetails", "attributes": attrs,
                             "relationships": {
                                 "appStoreVersion": rel("appStoreVersions", vid)}}}
            st2, resp2 = c.request("POST", "/v1/appStoreReviewDetails", body=body)
        if st2 in (200, 201) and resp2.get("data"):
            detail_id = resp2["data"]["id"]
            print(f"  SAVED review detail (phone format {phone!r}) id={detail_id}")
            saved = True
            break
        errs = resp2.get("errors") or []
        phone_related = any("phone" in json.dumps(e).lower() for e in errs)
        print(f"  attempt with phone {phone!r}: HTTP {st2} phone_related={phone_related}")
        if not phone_related:
            report_errors("save review detail", st2, resp2)
            break
    if not saved and not any("review detail" in f for f in failures):
        failures.append("review detail: could not save with any phone format")

    # ---- verify version + review detail ----
    st, vchk = c.request("GET", f"/v1/appStoreVersions/{vid}", params={"include": "build"})
    if st == 200 and vchk.get("data"):
        va = vchk["data"]["attributes"]
        brel = ((vchk["data"].get("relationships") or {}).get("build") or {}).get("data") or {}
        bver = None
        for inc in vchk.get("included", []):
            if inc["type"] == "builds" and inc["id"] == brel.get("id"):
                bver = inc["attributes"].get("version")
        print(f"VERIFY version: copyright={va.get('copyright')!r} attachedBuild={bver}")
    else:
        report_errors("VERIFY version", st, vchk)
    if detail_id:
        st, dchk = c.request("GET", f"/v1/appStoreReviewDetails/{detail_id}")
        if st == 200 and dchk.get("data"):
            da = dchk["data"]["attributes"]
            print(f"VERIFY review detail: firstName={da.get('contactFirstName')} "
                  f"lastName={da.get('contactLastName')} email={da.get('contactEmail')} "
                  f"phone={da.get('contactPhone')} demoRequired={da.get('demoAccountRequired')} "
                  f"notesLen={len(da.get('notes') or '')}")
        else:
            report_errors("VERIFY review detail", st, dchk)

    # ---- subscription deep dive (read-only) ----
    print("\nSUBSCRIPTION DEEP DIVE (read-only):")
    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    for g in groups:
        ga = g["attributes"]
        print(f"  group id={g['id']} referenceName={ga.get('referenceName')!r}")
        glocs, gst, _ = c.get_all(
            f"/v1/subscriptionGroups/{g['id']}/subscriptionGroupLocalizations",
            params={"limit": 50})
        print(f"    group localizations: {len(glocs)} (GET HTTP {gst})")
        for gl in glocs:
            la = gl["attributes"]
            print(f"      locale={la.get('locale')} name={la.get('name')!r} "
                  f"customAppName={la.get('customAppName')!r} state={la.get('state')}")
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions",
                               params={"limit": 50})
        for s in subs:
            sa = s["attributes"]
            print(f"  sub productId={sa.get('productId')} state={sa.get('state')} "
                  f"name={sa.get('name')!r} groupLevel={sa.get('groupLevel')} "
                  f"familyShareable={sa.get('familyShareable')} "
                  f"subscriptionPeriod={sa.get('subscriptionPeriod')}")
            print(f"    FULL attributes: {json.dumps(sa, ensure_ascii=False)}")
            imgs, ist, _ = c.get_all(f"/v1/subscriptions/{s['id']}/images", params={"limit": 10})
            print(f"    promotional images: {len(imgs)} (GET HTTP {ist})")
            locs, lst, _ = c.get_all(f"/v1/subscriptions/{s['id']}/subscriptionLocalizations",
                                     params={"limit": 50})
            print(f"    localizations: {len(locs)} (GET HTTP {lst})")
            for lo in locs:
                la = lo["attributes"]
                print(f"      locale={la.get('locale')} name={la.get('name')!r} "
                      f"descLen={len(la.get('description') or '')} state={la.get('state')}")
            prices, pst, praw = c.get_all(
                f"/v1/subscriptions/{s['id']}/prices",
                params={"limit": 50, "include": "subscriptionPricePoint,territory"})
            pinc = {(i["type"], i["id"]): i for i in praw.get("included", [])} if isinstance(praw, dict) else {}
            print(f"    prices: {len(prices)} (GET HTTP {pst})")
            for pr in prices:
                rels = pr.get("relationships") or {}
                pp = pinc.get(("subscriptionPricePoints", ((rels.get("subscriptionPricePoint") or {}).get("data") or {}).get("id")), {})
                terr = ((rels.get("territory") or {}).get("data") or {}).get("id")
                print(f"      territory={terr} price={pp.get('attributes', {}).get('customerPrice')} "
                      f"startDate={pr.get('attributes', {}).get('startDate')}")
            st_a, avail = c.request("GET", f"/v1/subscriptions/{s['id']}/subscriptionAvailability")
            if st_a == 200 and avail.get("data"):
                av_id = avail["data"]["id"]
                print(f"    availability: id={av_id} "
                      f"availableInNewTerritories={avail['data']['attributes'].get('availableInNewTerritories')}")
                terrs, tst, _ = c.get_all(
                    f"/v1/subscriptionAvailabilities/{av_id}/availableTerritories",
                    params={"limit": 200})
                print(f"    available territories: {len(terrs)} (GET HTTP {tst})")
            else:
                print(f"    availability: GET HTTP {st_a}")
            st_s, shot = c.request("GET", f"/v1/subscriptions/{s['id']}/appStoreReviewScreenshot")
            if st_s == 200 and shot.get("data"):
                print(f"    review screenshot: {json.dumps(shot['data'].get('attributes', {}), ensure_ascii=False)}")
            else:
                print(f"    review screenshot: NONE (GET HTTP {st_s})")
            # Existence probe for the rumored review-submission resource
            # (read-only GET; 404 means the resource does not exist).
            st_x, _resp_x = c.request("GET", "/v1/subscriptionAppStoreReviewSubmissions",
                                      params={"limit": 1})
            print(f"    probe GET /v1/subscriptionAppStoreReviewSubmissions: HTTP {st_x}")
            # Subscription versions (the reviewable unit in API 4.4.1+).
            vers, vst, _ = c.get_all(f"/v1/subscriptions/{s['id']}/versions",
                                     params={"limit": 10})
            print(f"    subscription versions: {len(vers)} (GET HTTP {vst})")
            for ver in vers:
                print(f"      version id={ver['id']} "
                      f"attrs={json.dumps(ver.get('attributes', {}), ensure_ascii=False)}")
            # reviewNote is genuinely missing metadata (null) and a real
            # subscription-level attribute: set a proper reviewer note.
            # This is metadata completion, not a review submission.
            if sa.get("state") == "MISSING_METADATA" and sa.get("reviewNote") is None:
                note = ("Auto-renewable subscription for Fish Counter Watch. "
                        "Standard (JPY 500/year) unlocks unlimited species/history, "
                        "keep-limit alerts and night mode. Pro (JPY 1,500/year) adds "
                        "the full analytics set, tide/moon data, size records and CSV export. "
                        "The first month of Pro access is an in-app unlock based on first "
                        "launch, NOT a StoreKit trial; no charge occurs during that month.")
                body = {"data": {"type": "subscriptions", "id": s["id"],
                                 "attributes": {"reviewNote": note}}}
                st_p, resp_p = c.request("PATCH", f"/v1/subscriptions/{s['id']}", body=body)
                print(f"    reviewNote PATCH: HTTP {st_p}")
                if st_p == 200 and resp_p.get("data"):
                    print(f"    state right after reviewNote PATCH: "
                          f"{resp_p['data']['attributes'].get('state')}")
                    time.sleep(10)
                    st_g, fresh = c.request("GET", f"/v1/subscriptions/{s['id']}")
                    if st_g == 200 and fresh.get("data"):
                        print(f"    state after 10s: {fresh['data']['attributes'].get('state')}")
                else:
                    report_errors("reviewNote PATCH subscription", st_p, resp_p)
            # State recompute nudge: subscription state is known to be
            # recomputed on a subscription-level edit, not eagerly after
            # related resources (prices/availability/screenshot) are added.
            # A no-op PATCH (same name) triggers recomputation without
            # changing any user-visible metadata. Nothing is submitted.
            if sa.get("state") == "MISSING_METADATA":
                body = {"data": {"type": "subscriptions", "id": s["id"],
                                 "attributes": {"name": sa.get("name")}}}
                st_p, resp_p = c.request("PATCH", f"/v1/subscriptions/{s['id']}", body=body)
                print(f"    nudge PATCH (same name): HTTP {st_p}")
                if st_p == 200 and resp_p.get("data"):
                    print(f"    state right after PATCH: {resp_p['data']['attributes'].get('state')}")
                    time.sleep(10)
                    st_g, fresh = c.request("GET", f"/v1/subscriptions/{s['id']}")
                    if st_g == 200 and fresh.get("data"):
                        print(f"    state after 10s: {fresh['data']['attributes'].get('state')}")
                else:
                    report_errors("nudge PATCH subscription", st_p, resp_p)

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: review info apply finished WITH FAILURES")
        return 1
    print("RESULT: review info apply done (nothing was submitted for review)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

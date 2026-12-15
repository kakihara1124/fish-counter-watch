#!/usr/bin/env python3
"""Submit Fish Counter Watch v1.0 + both subscriptions for App Store review.

Uses the reviewSubmissions API (ASC API 4.4.1+ versioned model):
  1. Preflight diagnostics (version copyright, build export compliance,
     price schedule, subscription / group version states).
  2. Find (or create) the app's review submission for platform IOS.
  3. Add reviewSubmissionItems for:
       - the appStoreVersion,
       - each subscription's subscriptionVersion (Pro / Standard),
       - the subscriptionGroupVersion (first submission of the group).
     (The old `subscription` relationship no longer exists on
     reviewSubmissionItems; versions are the reviewable entities.)
  4. PATCH the submission with submitted=true.
  5. Verify and print the resulting states (submission, version, subs).

On any item-add failure the FULL error body (including
meta.associatedErrors, which names the failing gates) is printed and
the submission is NOT submitted.

Idempotent: if a submission is already WAITING_FOR_REVIEW / IN_REVIEW,
nothing is changed and the current states are reported instead.

Expected build guard: refuses to submit unless the version's attached
build version equals EXPECTED_BUILD (default "127").

Auth: ES256 JWT, same method as scripts/asc_review_info.py.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, EXPECTED_BUILD (optional)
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
EXPECTED_BUILD = os.environ.get("EXPECTED_BUILD", "127")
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
    for e in errs:
        msg = f"{label}: HTTP {status} code={e.get('code')} title={e.get('title')} detail={e.get('detail')}"
        print(f"  !! {msg}")
        failures.append(msg)
    meta = data.get("meta")
    if meta:
        print(f"  !! {label} meta: {json.dumps(meta, ensure_ascii=False)[:4000]}")
    # Full body dump: associatedErrors may be nested inside error objects.
    print(f"  !! {label} FULL BODY: {json.dumps(data, ensure_ascii=False)[:8000]}")


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def item_targets(item):
    """Return set of (type, id) a reviewSubmissionItem points at."""
    out = set()
    for key, r in (item.get("relationships") or {}).items():
        d = (r or {}).get("data")
        if d:
            out.add((d.get("type"), d.get("id")))
    return out


def editable_version_of(versions):
    """Pick the version in an editable (PREPARE_FOR_SUBMISSION) state."""
    for v in versions:
        if v["attributes"].get("state") == "PREPARE_FOR_SUBMISSION":
            return v
    return versions[0] if versions else None


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    # ---- editable version + attached build guard ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "build"})
    version = next((v for v in versions
                    if v["attributes"].get("appStoreState") == "PREPARE_FOR_SUBMISSION"), None)
    if version is None:
        # Resume case: once a version is attached to the active review
        # submission, its appStoreState becomes READY_FOR_REVIEW (measured
        # 2026-12-14: item-add succeeded, submit was interrupted). Accept
        # it and continue; the submission scan below still no-ops if a
        # submission is already WAITING_FOR_REVIEW / IN_REVIEW.
        version = next((v for v in versions
                        if v["attributes"].get("appStoreState") == "READY_FOR_REVIEW"), None)
        if version is not None:
            print("note: version is READY_FOR_REVIEW (already attached to a "
                  "review submission); resuming submission flow")
    if version is None:
        # Resubmission case (added 2026-12-15 for the Guideline 3.1.2
        # rejection): after a rejection the version's appStoreState is
        # REJECTED while its metadata is editable again. Accept it; the
        # item-add below moves it back into the review flow.
        version = next((v for v in versions
                        if v["attributes"].get("appStoreState") == "REJECTED"), None)
        if version is not None:
            print("note: version is REJECTED (resubmission after rejection); "
                  "continuing submission flow")
    if version is None:
        for v in versions:
            print(f"version {v['attributes'].get('versionString')} "
                  f"state={v['attributes'].get('appStoreState')}")
        print("RESULT: no PREPARE_FOR_SUBMISSION version (already submitted?)")
        return 1
    vid = version["id"]
    brel = ((version.get("relationships") or {}).get("build") or {}).get("data") or {}
    build_id = brel.get("id")
    bver = None
    for inc in raw.get("included", []) if isinstance(raw, dict) else []:
        if inc["type"] == "builds" and inc["id"] == build_id:
            bver = inc["attributes"].get("version")
    print(f"version id={vid} versionString={version['attributes'].get('versionString')} "
          f"attachedBuild={bver} expected={EXPECTED_BUILD}")
    if bver != EXPECTED_BUILD:
        print(f"RESULT: FAILED attached build is {bver!r}, expected {EXPECTED_BUILD!r}. Not submitting.")
        return 1

    # ---- preflight diagnostics ----
    print("---- PREFLIGHT ----")
    va = version["attributes"]
    print(f"version attrs: copyright={va.get('copyright')!r} releaseType={va.get('releaseType')}")
    if build_id:
        st, bdata = c.request("GET", f"/v1/builds/{build_id}")
        if st == 200 and bdata.get("data"):
            ba = bdata["data"]["attributes"]
            print(f"build attrs: version={ba.get('version')} processingState={ba.get('processingState')} "
                  f"usesNonExemptEncryption={ba.get('usesNonExemptEncryption')}")
        else:
            report_errors("GET build", st, bdata)
    st, ps = c.request("GET", f"/v1/apps/{app_id}/appPriceSchedule",
                       params={"include": "manualPrices,automaticPrices,baseTerritory"})
    if st == 200 and ps.get("data"):
        inc = ps.get("included", [])
        manual = [i for i in inc if i["type"] == "appPrices"]
        base = [i for i in inc if i["type"] == "territories"]
        print(f"priceSchedule: manualPrices={len(manual)} baseTerritory={[t['id'] for t in base]}")
    else:
        report_errors("GET appPriceSchedule", st, ps)
    infos, _, _ = c.get_all(f"/v1/apps/{app_id}/appInfos", params={"limit": 10})
    for info in infos:
        ia = info["attributes"]
        print(f"appInfo: state={ia.get('appStoreState')} "
              f"contentRightsDeclaration={ia.get('contentRightsDeclaration')!r}")

    # ---- subscriptions + their versions ----
    subs_by_pid = {}
    sub_versions = {}   # productId -> subscriptionVersion resource
    group_versions = []  # subscriptionGroupVersion resources
    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    for g in groups:
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions",
                               params={"limit": 50})
        for s in subs:
            subs_by_pid[s["attributes"].get("productId")] = s
        gvers, gst, graw = c.get_all(f"/v1/subscriptionGroups/{g['id']}/versions",
                                     params={"limit": 50})
        if gst >= 300:
            report_errors("GET subscriptionGroup versions", gst, graw)
        for gv in gvers:
            print(f"groupVersion id={gv['id']} state={gv['attributes'].get('state')}")
            group_versions.append(gv)
    for pid in SUB_PRODUCT_IDS:
        s = subs_by_pid.get(pid)
        if s is None:
            print(f"RESULT: FAILED subscription not found: {pid}")
            return 1
        print(f"sub {pid} id={s['id']} state(before)={s['attributes'].get('state')}")
        svers, sst, sraw = c.get_all(f"/v1/subscriptions/{s['id']}/versions",
                                     params={"limit": 50})
        if sst >= 300:
            report_errors(f"GET subscription versions {pid}", sst, sraw)
            return 1
        for sv in svers:
            print(f"  subscriptionVersion id={sv['id']} state={sv['attributes'].get('state')}")
        ev = editable_version_of(svers)
        if ev is None:
            print(f"RESULT: FAILED no versions for subscription {pid}")
            return 1
        sub_versions[pid] = ev
        # Diagnostic: what is attached to the subscriptionVersion?
        svid = ev["id"]
        print(f"  subscriptionVersion attrs: {json.dumps(ev['attributes'], ensure_ascii=False)}")
        print(f"  subscriptionVersion relationships: "
              f"{json.dumps({k: (v or {}).get('data') for k, v in (ev.get('relationships') or {}).items()}, ensure_ascii=False)}")
        st2, shot = c.request("GET", f"/v1/subscriptionVersions/{svid}/appStoreReviewScreenshot")
        print(f"  GET subscriptionVersion appStoreReviewScreenshot: HTTP {st2} "
              f"{json.dumps(shot, ensure_ascii=False)[:600]}")
        st3, locs = c.request("GET", f"/v1/subscriptionVersions/{svid}/localizations")
        print(f"  GET subscriptionVersion localizations: HTTP {st3} count={len(locs.get('data', []))}")
        sattrs = s["attributes"]
        print(f"  subscription attrs: reviewNote={sattrs.get('reviewNote')!r} "
              f"familySharable={sattrs.get('familySharable')} groupLevel={sattrs.get('groupLevel')}")

    # ---- find or create review submission ----
    subs_list, st, raw_s = c.get_all(f"/v1/apps/{app_id}/reviewSubmissions",
                                     params={"limit": 50})
    if st >= 300:
        report_errors("GET reviewSubmissions", st, raw_s)
        return 1
    active = None
    resubmit = False
    for rs in subs_list:
        state = rs["attributes"].get("state")
        print(f"existing reviewSubmission id={rs['id']} state={state} "
              f"platform={rs['attributes'].get('platform')} submittedDate={rs['attributes'].get('submittedDate')}")
        if state in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
            print("RESULT: a submission is already in review. Nothing changed.")
            return 0
    # Resubmission after rejection (measured 2026-12-15): the rejected
    # submission stays in UNRESOLVED_ISSUES and still holds all of its
    # items. Reuse THAT submission and re-submit it as-is. Never reuse a
    # bare READY_FOR_REVIEW draft: unrelated drafts exist (e.g. the store
    # header asset draft) and adding our items there fails with
    # ITEM_PART_OF_ANOTHER_SUBMISSION / SUBSCRIPTION_NOT_SUBMITTABLE.
    for rs in subs_list:
        if rs["attributes"].get("state") == "UNRESOLVED_ISSUES":
            active = rs
            resubmit = True
            print(f"resubmission mode: reusing UNRESOLVED_ISSUES submission {rs['id']}")
            break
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

    # ---- ensure items ----
    items, st, raw_i = c.get_all(f"/v1/reviewSubmissions/{rsid}/items",
                                 params={"limit": 200})
    if st >= 300:
        report_errors("GET reviewSubmission items", st, raw_i)
        return 1
    have = set()
    for it in items:
        have |= item_targets(it)
        print(f"existing item id={it['id']} state={it['attributes'].get('state')} targets={sorted(item_targets(it))}")

    if resubmit and items:
        # The rejected submission still holds its items (verified via
        # ITEM_PART_OF_ANOTHER_SUBMISSION when adding elsewhere). Adding
        # them again is neither possible nor needed: skip straight to
        # re-submitting this submission.
        print(f"resubmission mode: {len(items)} item(s) already attached; "
              "skipping item-add phase")
        wanted = []
    else:
        wanted = [("appStoreVersions", vid, "appStoreVersion")]
        for pid in SUB_PRODUCT_IDS:
            sv = sub_versions[pid]
            wanted.append(("subscriptionVersions", sv["id"], "subscriptionVersion"))
        for gv in group_versions:
            # PREPARE_FOR_SUBMISSION: first submission. DEVELOPER_REJECTED:
            # resubmission after the rejected submission was cancelled
            # (measured 2026-12-15: cancelling 056a285c moved the group
            # version and both subscriptionVersions to DEVELOPER_REJECTED,
            # which is an editable, re-submittable state).
            if gv["attributes"].get("state") in ("PREPARE_FOR_SUBMISSION",
                                                  "DEVELOPER_REJECTED"):
                wanted.append(("subscriptionGroupVersions", gv["id"], "subscriptionGroupVersion"))
    for rtype, rid, relkey in wanted:
        if (rtype, rid) in have:
            print(f"item already present: {rtype} {rid}")
            continue
        body = {"data": {"type": "reviewSubmissionItems",
                         "relationships": {
                             "reviewSubmission": rel("reviewSubmissions", rsid),
                             relkey: rel(rtype, rid)}}}
        st, resp = c.request("POST", "/v1/reviewSubmissionItems", body=body)
        already = any("was already added" in (e.get("title") or "")
                      for e in (resp.get("errors") or []))
        if st == 201 and resp.get("data"):
            print(f"added item: {rtype} {rid} -> item id={resp['data']['id']} "
                  f"state={resp['data']['attributes'].get('state')}")
        elif already:
            # The GET items listing does not always expose the item's
            # target relationship, so presence detection can miss an
            # existing item; the API's own "was already added" 409 is
            # authoritative and is a successful idempotent outcome.
            print(f"item already present (per API 409): {rtype} {rid}")
        else:
            report_errors(f"POST reviewSubmissionItem {rtype}", st, resp)
    if failures:
        print("RESULT: FAILED while adding items. NOT submitting.")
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

    # ---- verify after a short wait ----
    time.sleep(10)
    st, chk = c.request("GET", f"/v1/reviewSubmissions/{rsid}")
    if st == 200 and chk.get("data"):
        ca = chk["data"]["attributes"]
        print(f"VERIFY reviewSubmission: state={ca.get('state')} submittedDate={ca.get('submittedDate')}")
    else:
        report_errors("VERIFY reviewSubmission", st, chk)
    st, vchk = c.request("GET", f"/v1/appStoreVersions/{vid}", params={"include": "build"})
    if st == 200 and vchk.get("data"):
        va2 = vchk["data"]["attributes"]
        brel2 = ((vchk["data"].get("relationships") or {}).get("build") or {}).get("data") or {}
        bver2 = None
        for inc in vchk.get("included", []):
            if inc["type"] == "builds" and inc["id"] == brel2.get("id"):
                bver2 = inc["attributes"].get("version")
        print(f"VERIFY version: state={va2.get('appStoreState')} attachedBuild={bver2}")
    else:
        report_errors("VERIFY version", st, vchk)
    for pid in SUB_PRODUCT_IDS:
        sid = subs_by_pid[pid]["id"]
        st, schk = c.request("GET", f"/v1/subscriptions/{sid}")
        if st == 200 and schk.get("data"):
            print(f"VERIFY sub {pid}: state={schk['data']['attributes'].get('state')}")
        else:
            report_errors(f"VERIFY sub {pid}", st, schk)
        svid = sub_versions[pid]["id"]
        st, svchk = c.request("GET", f"/v1/subscriptionVersions/{svid}")
        if st == 200 and svchk.get("data"):
            print(f"VERIFY subscriptionVersion {pid}: state={svchk['data']['attributes'].get('state')}")
        else:
            report_errors(f"VERIFY subscriptionVersion {pid}", st, svchk)

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: submission finished WITH FAILURES")
        return 1
    print("RESULT: submission completed and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())

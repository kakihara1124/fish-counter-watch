#!/usr/bin/env python3
"""Resubmit Fish Counter Watch after the Guideline 3.1.2 rejection.

Measured situation (2026-12-15, see submission-prep-status.md 第8弾):
  - The rejected reviewSubmission (state=UNRESOLVED_ISSUES) still holds
    4 items: subscriptionGroupVersion + 2 subscriptionVersions in
    READY_FOR_REVIEW, and the appStoreVersion item in state=REJECTED.
  - PATCH submitted=true on that submission fails with 409
    ("Version is not ready to be submitted yet") because the version
    item is stuck in REJECTED.

This script performs the item swap on THAT submission only:
  1. Diagnostics: app, version (must be REJECTED, attached build must
     equal EXPECTED_BUILD), all submissions, items of the
     UNRESOLVED_ISSUES submission.
  2. DELETE the REJECTED appStoreVersion item from the submission.
  3. Re-add the appStoreVersion as a fresh item to the same submission.
  4. PATCH submitted=true.
  5. Verify submission / version / subscription states.

Safety rails:
  - Operates ONLY on the unique UNRESOLVED_ISSUES submission. The
    READY_FOR_REVIEW header-asset draft is never touched.
  - The item deleted must target our appStoreVersion and be in state
    REJECTED (cross-checked: it must be the only REJECTED item).
  - On any unexpected failure the script stops and reports; it does
    not improvise a second strategy in the same run.

Auth: ES256 JWT, same method as scripts/asc_submit.py.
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
    print(f"  !! {label} FULL BODY: {json.dumps(data, ensure_ascii=False)[:8000]}")


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def item_targets(item):
    out = set()
    for key, r in (item.get("relationships") or {}).items():
        d = (r or {}).get("data")
        if d:
            out.add((d.get("type"), d.get("id")))
    return out


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    # ---- version: must be the REJECTED 1.0 with build 127 attached ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "build"})
    version = next((v for v in versions
                    if v["attributes"].get("appStoreState") == "REJECTED"), None)
    if version is None:
        for v in versions:
            print(f"version {v['attributes'].get('versionString')} "
                  f"state={v['attributes'].get('appStoreState')}")
        print("RESULT: STOP - no REJECTED version found; situation changed, not proceeding.")
        return 1
    vid = version["id"]
    brel = ((version.get("relationships") or {}).get("build") or {}).get("data") or {}
    build_id = brel.get("id")
    bver = None
    for inc in raw.get("included", []) if isinstance(raw, dict) else []:
        if inc["type"] == "builds" and inc["id"] == build_id:
            bver = inc["attributes"].get("version")
    print(f"version id={vid} versionString={version['attributes'].get('versionString')} "
          f"state=REJECTED attachedBuild={bver} expected={EXPECTED_BUILD}")
    if bver != EXPECTED_BUILD:
        print(f"RESULT: STOP - attached build is {bver!r}, expected {EXPECTED_BUILD!r}.")
        return 1

    # ---- find the unique UNRESOLVED_ISSUES submission ----
    subs_list, st, raw_s = c.get_all(f"/v1/apps/{app_id}/reviewSubmissions",
                                     params={"limit": 50})
    if st >= 300:
        report_errors("GET reviewSubmissions", st, raw_s)
        return 1
    unresolved = []
    for rs in subs_list:
        state = rs["attributes"].get("state")
        print(f"reviewSubmission id={rs['id']} state={state} "
              f"platform={rs['attributes'].get('platform')} "
              f"submittedDate={rs['attributes'].get('submittedDate')}")
        if state in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
            print("RESULT: STOP - a submission is already in review; nothing to fix.")
            return 0
        if state == "UNRESOLVED_ISSUES":
            unresolved.append(rs)
    if len(unresolved) != 1:
        print(f"RESULT: STOP - expected exactly 1 UNRESOLVED_ISSUES submission, "
              f"found {len(unresolved)}.")
        return 1
    rsid = unresolved[0]["id"]
    print(f"target submission: {rsid} (UNRESOLVED_ISSUES)")

    # ---- inspect its items ----
    def fetch_items():
        items, st2, raw2 = c.get_all(
            f"/v1/reviewSubmissions/{rsid}/items",
            params={"limit": 200,
                    "include": "appStoreVersion,subscriptionVersion,subscriptionGroupVersion"})
        if st2 >= 300:
            report_errors("GET reviewSubmission items", st2, raw2)
            return None
        return items

    items = fetch_items()
    if items is None:
        return 1
    for it in items:
        print(f"item id={it['id']} state={it['attributes'].get('state')} "
              f"targets={sorted(item_targets(it))}")

    version_items = [it for it in items
                     if ("appStoreVersions", vid) in item_targets(it)]
    rejected_items = [it for it in items
                      if it["attributes"].get("state") == "REJECTED"]
    if not version_items:
        # Fallback identification (measured 2026-12-15: the version item
        # is the ONLY item in state REJECTED; relationships are not
        # always exposed by the items listing).
        if len(rejected_items) == 1 and len(items) >= 2:
            version_items = rejected_items
            print("note: version item identified as the unique REJECTED item "
                  "(relationships not exposed by items listing)")
    if len(version_items) != 1:
        print(f"RESULT: STOP - expected exactly 1 version item in submission, "
              f"found {len(version_items)}.")
        return 1
    vitem = version_items[0]
    if vitem["attributes"].get("state") != "REJECTED":
        print(f"RESULT: STOP - version item state is "
              f"{vitem['attributes'].get('state')}, not REJECTED; "
              "situation differs from the measured one.")
        return 1
    print(f"version item to swap: id={vitem['id']} state=REJECTED")

    # ---- step 1: delete the REJECTED version item ----
    st, resp = c.request("DELETE", f"/v1/reviewSubmissionItems/{vitem['id']}")
    if st in (200, 204):
        print(f"DELETED version item {vitem['id']} (HTTP {st})")
    else:
        report_errors("DELETE reviewSubmissionItem (version)", st, resp)
        print("RESULT: STOP - could not delete the REJECTED version item. "
              "Not improvising another strategy in this run.")
        return 1

    items = fetch_items()
    if items is None:
        return 1
    for it in items:
        print(f"after-delete item id={it['id']} state={it['attributes'].get('state')} "
              f"targets={sorted(item_targets(it))}")
    if any(("appStoreVersions", vid) in item_targets(it) for it in items):
        print("RESULT: STOP - version item still present after DELETE.")
        return 1
    print(f"after delete: {len(items)} item(s) remain (subscriptions/group expected)")

    st, vchk = c.request("GET", f"/v1/appStoreVersions/{vid}")
    if st == 200 and vchk.get("data"):
        print(f"version state after item delete: "
              f"{vchk['data']['attributes'].get('appStoreState')}")

    # ---- step 2: re-add the version item to the same submission ----
    body = {"data": {"type": "reviewSubmissionItems",
                     "relationships": {
                         "reviewSubmission": rel("reviewSubmissions", rsid),
                         "appStoreVersion": rel("appStoreVersions", vid)}}}
    st, resp = c.request("POST", "/v1/reviewSubmissionItems", body=body)
    if st == 201 and resp.get("data"):
        nit = resp["data"]
        print(f"ADDED version item: id={nit['id']} "
              f"state={nit['attributes'].get('state')}")
    else:
        report_errors("POST reviewSubmissionItem (version, re-add)", st, resp)
        print("RESULT: STOP - version item deleted but re-add failed. "
              "The submission now lacks the version item; it can be "
              "re-added by a later run or from ASC Web.")
        return 1

    # ---- step 3: confirm states before submitting ----
    time.sleep(5)
    items = fetch_items()
    if items is None:
        return 1
    for it in items:
        print(f"pre-submit item id={it['id']} state={it['attributes'].get('state')} "
              f"targets={sorted(item_targets(it))}")
    st, vchk = c.request("GET", f"/v1/appStoreVersions/{vid}", params={"include": "build"})
    vstate = None
    bver2 = None
    if st == 200 and vchk.get("data"):
        vstate = vchk["data"]["attributes"].get("appStoreState")
        brel2 = ((vchk["data"].get("relationships") or {}).get("build") or {}).get("data") or {}
        for inc in vchk.get("included", []):
            if inc["type"] == "builds" and inc["id"] == brel2.get("id"):
                bver2 = inc["attributes"].get("version")
    print(f"pre-submit version: state={vstate} attachedBuild={bver2}")
    if bver2 != EXPECTED_BUILD:
        print(f"RESULT: STOP - attached build changed to {bver2!r}; not submitting.")
        return 1
    bad = [it for it in items if it["attributes"].get("state") == "REJECTED"]
    if bad:
        print(f"RESULT: STOP - {len(bad)} item(s) still REJECTED after swap; "
              "not submitting.")
        return 1

    # ---- step 4: submit ----
    body = {"data": {"type": "reviewSubmissions", "id": rsid,
                     "attributes": {"submitted": True}}}
    st, resp = c.request("PATCH", f"/v1/reviewSubmissions/{rsid}", body=body)
    if st == 200 and resp.get("data"):
        ra = resp["data"]["attributes"]
        print(f"SUBMITTED: state={ra.get('state')} submittedDate={ra.get('submittedDate')}")
    else:
        report_errors("PATCH reviewSubmissions submitted=true", st, resp)
        print("RESULT: STOP - submit PATCH failed after item swap.")
        return 1

    # ---- step 5: verify ----
    time.sleep(10)
    st, chk = c.request("GET", f"/v1/reviewSubmissions/{rsid}")
    if st == 200 and chk.get("data"):
        ca = chk["data"]["attributes"]
        print(f"VERIFY reviewSubmission: state={ca.get('state')} "
              f"submittedDate={ca.get('submittedDate')}")
    else:
        report_errors("VERIFY reviewSubmission", st, chk)
    st, vchk = c.request("GET", f"/v1/appStoreVersions/{vid}", params={"include": "build"})
    if st == 200 and vchk.get("data"):
        va2 = vchk["data"]["attributes"]
        brel2 = ((vchk["data"].get("relationships") or {}).get("build") or {}).get("data") or {}
        bver3 = None
        for inc in vchk.get("included", []):
            if inc["type"] == "builds" and inc["id"] == brel2.get("id"):
                bver3 = inc["attributes"].get("version")
        print(f"VERIFY version: state={va2.get('appStoreState')} attachedBuild={bver3}")
    else:
        report_errors("VERIFY version", st, vchk)

    subs_by_pid = {}
    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    for g in groups:
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions",
                               params={"limit": 50})
        for s in subs:
            subs_by_pid[s["attributes"].get("productId")] = s
    for pid in SUB_PRODUCT_IDS:
        s = subs_by_pid.get(pid)
        if s is None:
            print(f"VERIFY sub {pid}: NOT FOUND")
            failures.append(f"subscription not found at verify: {pid}")
            continue
        print(f"VERIFY sub {pid}: state={s['attributes'].get('state')}")
        svers, sst, _ = c.get_all(f"/v1/subscriptions/{s['id']}/versions",
                                  params={"limit": 50})
        for sv in svers:
            print(f"VERIFY subscriptionVersion {pid}: id={sv['id']} "
                  f"state={sv['attributes'].get('state')}")

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: resubmission finished WITH FAILURES")
        return 1
    print("RESULT: resubmission completed and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())

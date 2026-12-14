#!/usr/bin/env python3
"""Submit Fish Counter Watch v1.0 + both subscriptions for App Store review.

Uses the reviewSubmissions API:
  1. Find (or create) the app's review submission for platform IOS.
  2. Add reviewSubmissionItems for the appStoreVersion and for each
     subscription (Pro / Standard) that is not already an item.
  3. PATCH the submission with submitted=true.
  4. Verify and print the resulting states (submission, version, subs).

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


def item_targets(item):
    """Return set of (type, id) a reviewSubmissionItem points at."""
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

    # ---- editable version + attached build guard ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "build"})
    version = next((v for v in versions
                    if v["attributes"].get("appStoreState") == "PREPARE_FOR_SUBMISSION"), None)
    if version is None:
        # Maybe already submitted: report current states and stop.
        for v in versions:
            print(f"version {v['attributes'].get('versionString')} "
                  f"state={v['attributes'].get('appStoreState')}")
        print("RESULT: no PREPARE_FOR_SUBMISSION version (already submitted?)")
        return 1
    vid = version["id"]
    brel = ((version.get("relationships") or {}).get("build") or {}).get("data") or {}
    bver = None
    for inc in raw.get("included", []) if isinstance(raw, dict) else []:
        if inc["type"] == "builds" and inc["id"] == brel.get("id"):
            bver = inc["attributes"].get("version")
    print(f"version id={vid} versionString={version['attributes'].get('versionString')} "
          f"attachedBuild={bver} expected={EXPECTED_BUILD}")
    if bver != EXPECTED_BUILD:
        print(f"RESULT: FAILED attached build is {bver!r}, expected {EXPECTED_BUILD!r}. Not submitting.")
        return 1

    # ---- subscriptions ----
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
            print(f"RESULT: FAILED subscription not found: {pid}")
            return 1
        print(f"sub {pid} id={s['id']} state(before)={s['attributes'].get('state')}")

    # ---- find or create review submission ----
    subs_list, st, raw_s = c.get_all(f"/v1/apps/{app_id}/reviewSubmissions",
                                     params={"limit": 50})
    if st >= 300:
        report_errors("GET reviewSubmissions", st, raw_s)
        return 1
    active = None
    for rs in subs_list:
        state = rs["attributes"].get("state")
        print(f"existing reviewSubmission id={rs['id']} state={state} "
              f"platform={rs['attributes'].get('platform')} submittedDate={rs['attributes'].get('submittedDate')}")
        if state in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
            print("RESULT: a submission is already in review. Nothing changed.")
            return 0
        if state in ("READY_FOR_REVIEW", "UNRESOLVED_ISSUES") and active is None:
            active = rs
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

    wanted = [("appStoreVersions", vid, "appStoreVersion")]
    for pid in SUB_PRODUCT_IDS:
        wanted.append(("subscriptions", subs_by_pid[pid]["id"], "subscription"))
    for rtype, rid, relkey in wanted:
        if (rtype, rid) in have:
            print(f"item already present: {rtype} {rid}")
            continue
        body = {"data": {"type": "reviewSubmissionItems",
                         "relationships": {
                             "reviewSubmission": rel("reviewSubmissions", rsid),
                             relkey: rel(rtype, rid)}}}
        st, resp = c.request("POST", "/v1/reviewSubmissionItems", body=body)
        if st == 201 and resp.get("data"):
            print(f"added item: {rtype} {rid} -> item id={resp['data']['id']} "
                  f"state={resp['data']['attributes'].get('state')}")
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
        va = vchk["data"]["attributes"]
        brel2 = ((vchk["data"].get("relationships") or {}).get("build") or {}).get("data") or {}
        bver2 = None
        for inc in vchk.get("included", []):
            if inc["type"] == "builds" and inc["id"] == brel2.get("id"):
                bver2 = inc["attributes"].get("version")
        print(f"VERIFY version: state={va.get('appStoreState')} attachedBuild={bver2}")
    else:
        report_errors("VERIFY version", st, vchk)
    for pid in SUB_PRODUCT_IDS:
        sid = subs_by_pid[pid]["id"]
        st, schk = c.request("GET", f"/v1/subscriptions/{sid}")
        if st == 200 and schk.get("data"):
            print(f"VERIFY sub {pid}: state={schk['data']['attributes'].get('state')}")
        else:
            report_errors(f"VERIFY sub {pid}", st, schk)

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

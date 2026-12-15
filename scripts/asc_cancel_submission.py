#!/usr/bin/env python3
"""Cancel the rejected (UNRESOLVED_ISSUES) review submission.

Measured 2026-12-15 (submission-prep-status.md 第9弾):
  - DELETE on an already-submitted reviewSubmissionItem fails with
    409 STATE_ERROR.ENTITY_STATE_INVALID "Item was already submitted",
    so the REJECTED version item cannot be swapped out of submission
    056a285c.
  - Adding the version to any other submission fails with
    ITEM_PART_OF_ANOTHER_SUBMISSION while 056a285c holds it.

The API's mechanism to free the items is cancelling the submission
itself. Measured: DELETE /v1/reviewSubmissions/{id} does not exist
(403 FORBIDDEN_ERROR: allowed operations are CREATE, GET_COLLECTION,
GET_INSTANCE, UPDATE), so cancellation goes through UPDATE:
PATCH with attributes {"canceled": true}. This script does ONLY
that, with diagnostics before and after, so the existing
asc_submit.py flow can then create a fresh submission and add
version + subscriptions.

Safety rails:
  - Cancels ONLY the unique UNRESOLVED_ISSUES submission, and only
    after printing its items. The READY_FOR_REVIEW header-asset draft
    is never touched.
  - After the DELETE, verifies the submission is gone and prints the
    resulting states of the version, both subscriptionVersions and
    the subscriptionGroupVersion (expected: back to editable states).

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


def item_targets(item):
    out = set()
    for key, r in (item.get("relationships") or {}).items():
        d = (r or {}).get("data")
        if d:
            out.add((d.get("type"), d.get("id")))
    return out


def print_entity_states(c, app_id, label):
    versions, _, _ = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                               params={"limit": 50})
    for v in versions:
        print(f"[{label}] version {v['attributes'].get('versionString')} "
              f"id={v['id']} state={v['attributes'].get('appStoreState')}")
    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups",
                             params={"limit": 50})
    for g in groups:
        gvers, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/versions",
                                params={"limit": 50})
        for gv in gvers:
            print(f"[{label}] groupVersion id={gv['id']} "
                  f"state={gv['attributes'].get('state')}")
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions",
                               params={"limit": 50})
        for s in subs:
            pid = s["attributes"].get("productId")
            print(f"[{label}] sub {pid} state={s['attributes'].get('state')}")
            svers, _, _ = c.get_all(f"/v1/subscriptions/{s['id']}/versions",
                                    params={"limit": 50})
            for sv in svers:
                print(f"[{label}] subscriptionVersion {pid} id={sv['id']} "
                      f"state={sv['attributes'].get('state')}")


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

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
            print("RESULT: STOP - a submission is already in review; "
                  "cancelling nothing.")
            return 0
        if state == "UNRESOLVED_ISSUES":
            unresolved.append(rs)
    if len(unresolved) != 1:
        print(f"RESULT: STOP - expected exactly 1 UNRESOLVED_ISSUES submission, "
              f"found {len(unresolved)}.")
        return 1
    rsid = unresolved[0]["id"]
    print(f"target submission to cancel: {rsid}")

    items, st, raw_i = c.get_all(f"/v1/reviewSubmissions/{rsid}/items",
                                 params={"limit": 200})
    if st >= 300:
        report_errors("GET reviewSubmission items", st, raw_i)
        return 1
    for it in items:
        print(f"item id={it['id']} state={it['attributes'].get('state')} "
              f"targets={sorted(item_targets(it))}")

    print_entity_states(c, app_id, "before")

    # ---- cancel the submission (PATCH canceled=true frees its items) ----
    body = {"data": {"type": "reviewSubmissions", "id": rsid,
                     "attributes": {"canceled": True}}}
    st, resp = c.request("PATCH", f"/v1/reviewSubmissions/{rsid}", body=body)
    if st == 200 and resp.get("data"):
        ca = resp["data"]["attributes"]
        print(f"CANCELLED reviewSubmission {rsid} (HTTP {st}) "
              f"state={ca.get('state')}")
    else:
        report_errors("PATCH reviewSubmissions canceled=true (cancel)", st, resp)
        print("RESULT: STOP - could not cancel the UNRESOLVED_ISSUES submission.")
        return 1

    time.sleep(5)
    st, chk = c.request("GET", f"/v1/reviewSubmissions/{rsid}")
    if st == 404:
        print("VERIFY: cancelled submission no longer exists (HTTP 404)")
    elif st == 200 and chk.get("data"):
        print(f"VERIFY: submission still readable, "
              f"state={chk['data']['attributes'].get('state')}")
    else:
        print(f"VERIFY: GET cancelled submission returned HTTP {st}")

    subs_list2, st, _ = c.get_all(f"/v1/apps/{app_id}/reviewSubmissions",
                                  params={"limit": 50})
    for rs in subs_list2:
        print(f"after: reviewSubmission id={rs['id']} "
              f"state={rs['attributes'].get('state')}")

    print_entity_states(c, app_id, "after")

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: cancel finished WITH FAILURES")
        return 1
    print("RESULT: rejected submission cancelled; items freed")
    return 0


if __name__ == "__main__":
    sys.exit(main())

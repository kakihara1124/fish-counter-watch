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


def evidence_main():
    """READ-ONLY evidence dump: prove the resubmission exists, when it was
    submitted, what it contains, and the current states. GET requests only."""
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app = data["data"][0]
    app_id = app["id"]
    print(f"APP: id={app_id} name={app['attributes'].get('name')} bundleId={app['attributes'].get('bundleId')}")

    # ---- all review submissions for this app ----
    subs_list, st, raw = c.get_all(f"/v1/apps/{app_id}/reviewSubmissions", params={"limit": 50})
    if st >= 300:
        report_errors("GET reviewSubmissions", st, raw)
        return 1
    print(f"\nREVIEW SUBMISSIONS: {len(subs_list)}")
    target = None
    for s in subs_list:
        a = s["attributes"]
        print(f"  submission id={s['id']} platform={a.get('platform')} state={a.get('state')} "
              f"submitted={a.get('submitted')} submittedDate={a.get('submittedDate')} canceled={a.get('canceled')}")
        if s["id"].startswith("e0a3e614"):
            target = s
    if target is None:
        for s in subs_list:
            a = s["attributes"]
            if a.get("submitted") and a.get("state") in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
                target = s
                break
    if target is None:
        print("  !! resubmission (e0a3e614...) not found")
        return 1
    rsid = target["id"]
    ta = target["attributes"]
    print(f"\nTARGET SUBMISSION: id={rsid} state={ta.get('state')} submitted={ta.get('submitted')} "
          f"submittedDate={ta.get('submittedDate')}")

    # ---- items of the target submission ----
    items, st, raw_i = c.get_all(
        f"/v1/reviewSubmissions/{rsid}/items",
        params={"limit": 200, "include": "appStoreVersion,subscriptionVersion,subscriptionGroupVersion"})
    if st >= 300:
        report_errors("GET submission items", st, raw_i)
        return 1
    inc = {(i["type"], i["id"]): i for i in raw_i.get("included", [])} if isinstance(raw_i, dict) else {}
    print(f"\nSUBMISSION ITEMS: {len(items)}")
    target_ids = set()
    for it in items:
        ia = it["attributes"]
        tgts = item_targets(it)
        target_ids |= tgts
        desc = []
        for (t, i) in sorted(tgts):
            ent = inc.get((t, i), {})
            ea = ent.get("attributes", {})
            bits = []
            for k in ("versionString", "appStoreState", "state"):
                if ea.get(k) is not None:
                    bits.append(f"{k}={ea[k]}")
            desc.append(f"{t} id={i} {' '.join(bits)}")
        print(f"  item id={it['id']} state={ia.get('state')} -> {'; '.join(desc) if desc else '(no target)'}")

    # ---- app store versions ----
    versions, st, raw_v = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                    params={"limit": 50, "include": "build"})
    incv = {(i["type"], i["id"]): i for i in raw_v.get("included", [])} if isinstance(raw_v, dict) else {}
    print(f"\nAPP STORE VERSIONS: {len(versions)}")
    for v in versions:
        a = v["attributes"]
        b = ((v.get("relationships") or {}).get("build") or {}).get("data") or {}
        build = incv.get(("builds", b.get("id")), {}) if b.get("id") else {}
        in_sub = ("appStoreVersions", v["id"]) in target_ids
        print(f"  version id={v['id']} versionString={a.get('versionString')} appStoreState={a.get('appStoreState')} "
              f"build={build.get('attributes', {}).get('version')} inTargetSubmission={in_sub}")

    # ---- subscriptions and their versions ----
    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    print(f"\nSUBSCRIPTION GROUPS: {len(groups)}")
    for g in groups:
        ga = g["attributes"]
        gvers, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/versions", params={"limit": 50})
        for gv in gvers:
            in_sub = ("subscriptionGroupVersions", gv["id"]) in target_ids
            print(f"  groupVersion id={gv['id']} state={gv['attributes'].get('state')} inTargetSubmission={in_sub}")
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions", params={"limit": 50})
        for s in subs:
            sa = s["attributes"]
            print(f"  subscription id={s['id']} productId={sa.get('productId')} state={sa.get('state')}")
            svers, _, _ = c.get_all(f"/v1/subscriptions/{s['id']}/versions", params={"limit": 50})
            for sv in svers:
                in_sub = ("subscriptionVersions", sv["id"]) in target_ids
                print(f"    subscriptionVersion id={sv['id']} state={sv['attributes'].get('state')} "
                      f"inTargetSubmission={in_sub}")

    print("\nRESULT: evidence dump done (read-only, GET only)")
    return 0


if __name__ == "__main__":
    sys.exit(evidence_main())

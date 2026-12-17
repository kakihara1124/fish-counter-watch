#!/usr/bin/env python3
"""Inspect / fix the age rating declaration for Fish Counter Watch.

Context: ASC shows a banner asking to answer NEW age-rating questions
(location sharing and dating related). This script:
  - inspect mode (default, read-only): dumps ALL ageRatingDeclaration
    attributes including nulls, so unanswered questions are visible.
  - fix mode (--fix): for every QUESTION attribute that is currently null,
    sets the "not applicable" answer (NONE for enum questions, false for
    boolean questions), preserving all existing answers, in a single PATCH
    (the API requires all question attributes in one PATCH; verified
    2026-12-12). Type mismatches are adapted from ATTRIBUTE.TYPE errors.
    State/lock errors abort immediately without further attempts.

Non-question keys are never sent: kidsAgeBand, developerAgeRatingInfoUrl,
ageRatingOverride* and regional rating fields (grac*/korea*/brazil*).

Auth: ES256 JWT, same method as scripts/asc_inspect.py.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
"""
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "com.kakihara1124.fishcounterwatch"
APP_ID_KNOWN = "6846042454"

ENUM_QUESTIONS = [
    "alcoholTobaccoOrDrugUseOrReferences", "contests",
    "gamblingSimulated", "gunsOrOtherWeapons", "horrorOrFearThemes",
    "matureOrSuggestiveThemes", "medicalOrTreatmentInformation",
    "profanityOrCrudeHumor", "sexualContentGraphicAndNudity",
    "sexualContentOrNudity", "violenceCartoonOrFantasy", "violenceRealistic",
    "violenceRealisticProlongedGraphicOrSadistic",
]
BOOL_QUESTIONS = [
    "advertising", "ageAssurance", "datingAndRelationships", "gambling",
    "healthOrWellnessTopics", "lootBox", "messagingAndChat",
    "parentalControls", "sharedLocation", "socialMedia",
    "socialMediaAgeRestricted", "unrestrictedWebAccess",
    "userGeneratedContent",
]
# Keys that are not questionnaire answers; never PATCH them.
NON_QUESTION_EXACT = {"kidsAgeBand", "developerAgeRatingInfoUrl"}
NON_QUESTION_PREFIXES = ("ageRatingOverride", "grac", "korea", "brazil")


def is_question_key(k):
    if k in NON_QUESTION_EXACT:
        return False
    return not any(k.startswith(p) for p in NON_QUESTION_PREFIXES)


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


def dump_declaration(label, attrs):
    print(f"--- ageRatingDeclaration attributes ({label}) ---")
    null_q, answered_q, non_q = [], [], []
    for k in sorted(attrs):
        v = attrs[k]
        tag = "QUESTION" if is_question_key(k) else "non-question"
        print(f"  {k} = {v!r}  [{tag}]")
        if not is_question_key(k):
            non_q.append(k)
        elif v is None:
            null_q.append(k)
        else:
            answered_q.append(k)
    print(f"  answered questions: {len(answered_q)}, UNANSWERED (null) questions: {null_q}")
    return null_q


def version_states(c, app_id):
    versions, st, _ = c.get_all(f"/v1/apps/{app_id}/appStoreVersions", params={"limit": 50})
    out = []
    for v in versions:
        a = v["attributes"]
        out.append(f"version {a.get('versionString')} state={a.get('appStoreState')}")
    return out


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

    infos, st, _ = c.get_all(f"/v1/apps/{app_id}/appInfos", params={"limit": 50})
    for info in infos:
        print(f"appInfo id={info['id']} state={info['attributes'].get('appStoreState')}")
    info = next((i for i in infos if i["attributes"].get("appStoreState") != "READY_FOR_SALE"), None)
    if info is None:
        print("RESULT: FAILED no editable appInfo")
        return 1
    info_id = info["id"]
    info_state = info["attributes"].get("appStoreState")
    print(f"Using appInfo id={info_id} state={info_state}")

    for vs in version_states(c, app_id):
        print(f"BEFORE: {vs}")

    st, ard = c.request("GET", f"/v1/appInfos/{info_id}/ageRatingDeclaration")
    if st != 200 or not ard.get("data"):
        print(f"GET ageRatingDeclaration failed HTTP {st}: {json.dumps(ard)[:600]}")
        return 1
    ard_id = ard["data"]["id"]
    attrs = ard["data"].get("attributes") or {}
    print(f"ageRatingDeclaration id={ard_id}")
    null_questions = dump_declaration("BEFORE", attrs)

    if not null_questions:
        print("RESULT: no unanswered questions; nothing to fix")
        return 0
    if not fix:
        print(f"RESULT: inspect only; {len(null_questions)} unanswered question(s): {null_questions}")
        return 0

    # ---- fix mode: answer only the null questions, keep everything else ----
    new_attrs = {}
    for k, v in attrs.items():
        if not is_question_key(k):
            continue
        if v is not None:
            new_attrs[k] = v
        elif k in ENUM_QUESTIONS:
            new_attrs[k] = "NONE"
        else:
            # Known boolean questions, and unknown new keys: start with false;
            # ATTRIBUTE.TYPE errors flip them to "NONE" in the adapt loop.
            new_attrs[k] = False
    print(f"PATCH plan: {len(new_attrs)} question attributes; newly answering {null_questions} "
          f"-> {[ (k, new_attrs[k]) for k in null_questions ]}")

    patched = False
    for attempt in range(12):
        body = {"data": {"type": "ageRatingDeclarations", "id": ard_id, "attributes": new_attrs}}
        st2, resp = c.request("PATCH", f"/v1/ageRatingDeclarations/{ard_id}", body=body)
        if st2 == 200 and resp.get("data"):
            print(f"PATCHED ageRatingDeclaration (attempt {attempt + 1})")
            patched = True
            break
        errs = resp.get("errors") or []
        # State/lock errors: do not retry, do not force.
        lock = [e for e in errs if "STATE" in (e.get("code") or "") or
                "state" in (e.get("detail") or "").lower() and "not" in (e.get("detail") or "").lower()]
        if lock:
            print(f"ABORT: state/lock error on PATCH: {json.dumps(lock, ensure_ascii=False)[:800]}")
            print("RESULT: NOT PATCHED (locked or state-restricted); no changes made by this attempt")
            return 2
        adapted = False
        for e in errs:
            detail = e.get("detail") or ""
            m = re.search(r"attribute '([A-Za-z0-9]+)'", detail)
            if not m:
                continue
            key = m.group(1)
            if e.get("code") == "ENTITY_ERROR.ATTRIBUTE.TYPE":
                if isinstance(new_attrs.get(key), bool):
                    new_attrs[key] = "NONE"
                elif isinstance(new_attrs.get(key), str):
                    new_attrs[key] = False
                else:
                    new_attrs[key] = False
                print(f"    adapt: {key} type flipped -> {new_attrs[key]!r}")
                adapted = True
            elif e.get("code") == "ENTITY_ERROR.ATTRIBUTE.REQUIRED":
                if key not in new_attrs and is_question_key(key):
                    new_attrs[key] = False
                    print(f"    adapt: added required {key}=False")
                    adapted = True
        if not adapted:
            print(f"PATCH failed HTTP {st2}: {json.dumps(resp, ensure_ascii=False)[:1000]}")
            print("RESULT: NOT PATCHED (unadaptable error); stopping without further attempts")
            return 2
    if not patched:
        print("RESULT: NOT PATCHED (adaptation did not converge)")
        return 2

    # ---- verify ----
    st, ard2 = c.request("GET", f"/v1/appInfos/{info_id}/ageRatingDeclaration")
    if st == 200 and ard2.get("data"):
        attrs2 = ard2["data"].get("attributes") or {}
        null_after = dump_declaration("AFTER", attrs2)
        still = [k for k in null_questions if attrs2.get(k) is None]
        print(f"Previously unanswered now set: { {k: attrs2.get(k) for k in null_questions} }")
        if still:
            print(f"RESULT: PATCH accepted but still null: {still}")
            return 1
        print("VERIFY: all previously unanswered questions now have values")
    else:
        print(f"VERIFY GET failed HTTP {st}")
        return 1
    for vs in version_states(c, app_id):
        print(f"AFTER: {vs}")
    print("RESULT: age rating fix done and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())

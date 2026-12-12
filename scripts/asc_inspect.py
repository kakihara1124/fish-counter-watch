#!/usr/bin/env python3
"""Read-only inspection of App Store Connect state for Fish Counter Watch.

Reports: app info + localizations + categories, age rating declaration,
app store versions + localizations, subscription review screenshots,
app privacy (data usages) probe results, latest builds.

Auth: ES256 JWT, same method as scripts/asc_subscriptions.py.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (path to .p8 file)
No writes are performed (GET only).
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


def brief_errors(data, limit=300):
    errs = data.get("errors") or []
    if not errs:
        return ""
    e = errs[0]
    return f" code={e.get('code')} title={e.get('title')} detail={str(e.get('detail'))[:limit]}"


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        print(f"GET apps failed HTTP {status}{brief_errors(data)}")
        return 1
    app = data["data"][0]
    app_id = app["id"]
    print(f"APP: id={app_id} name={app['attributes'].get('name')} bundleId={app['attributes'].get('bundleId')} "
          f"primaryLocale={app['attributes'].get('primaryLocale')} sku={app['attributes'].get('sku')}")

    # ---- app infos + localizations + categories ----
    infos, st, raw = c.get_all(f"/v1/apps/{app_id}/appInfos",
                                params={"limit": 50, "include": "primaryCategory,secondaryCategory,appInfoLocalizations"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    print(f"\nAPP INFOS: {len(infos)}")
    app_info_id = None
    for info in infos:
        a = info["attributes"]
        print(f"  appInfo id={info['id']} state={a.get('appStoreState')}")
        rels = info.get("relationships") or {}
        for rel_name in ("primaryCategory", "secondaryCategory"):
            d = ((rels.get(rel_name) or {}).get("data")) or {}
            cat = included.get((d.get("type"), d.get("id")), {})
            print(f"    {rel_name}: {d.get('id')} {cat.get('attributes', {}).get('name') if cat else ''}")
        loc_ids = [d["id"] for d in ((rels.get("appInfoLocalizations") or {}).get("data") or [])]
        for lid in loc_ids:
            loc = included.get(("appInfoLocalizations", lid))
            if loc:
                la = loc["attributes"]
                print(f"    loc id={lid} locale={la.get('locale')} name={la.get('name')!r} subtitle={la.get('subtitle')!r} "
                      f"privacyPolicyUrl={la.get('privacyPolicyUrl')!r} privacyChoicesUrl={la.get('privacyChoicesUrl')!r}")
        if a.get("appStoreState") not in ("READY_FOR_SALE",):
            app_info_id = info["id"]

    if app_info_id:
        st, ard = c.request("GET", f"/v1/appInfos/{app_info_id}/ageRatingDeclaration")
        if st == 200 and ard.get("data"):
            aa = ard["data"]["attributes"]
            non_null = {k: v for k, v in aa.items() if v not in (None, "NONE") and k != "kidsAgeBand"}
            print(f"  ageRatingDeclaration: id={ard['data']['id']} kidsAgeBand={aa.get('kidsAgeBand')} nonDefault={non_null}")
        else:
            print(f"  ageRatingDeclaration: GET HTTP {st}{brief_errors(ard)}")

    # ---- app store versions + localizations ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "appStoreVersionLocalizations,build"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    print(f"\nAPP STORE VERSIONS: {len(versions)}")
    for v in versions:
        a = v["attributes"]
        print(f"  version id={v['id']} versionString={a.get('versionString')} state={a.get('appStoreState')} "
              f"platform={a.get('platform')} releaseType={a.get('releaseType')} createdDate={a.get('createdDate')}")
        rels = v.get("relationships") or {}
        b = ((rels.get("build") or {}).get("data")) or {}
        if b.get("id"):
            build = included.get(("builds", b["id"]), {})
            print(f"    build: id={b['id']} version={build.get('attributes', {}).get('version')} "
                  f"processingState={build.get('attributes', {}).get('processingState')}")
        else:
            print("    build: (none attached)")
        for d in ((rels.get("appStoreVersionLocalizations") or {}).get("data") or []):
            loc = included.get(("appStoreVersionLocalizations", d["id"]))
            if loc:
                la = loc["attributes"]
                desc = la.get("description") or ""
                print(f"    loc id={d['id']} locale={la.get('locale')} descLen={len(desc)} "
                      f"keywords={la.get('keywords')!r} promoLen={len(la.get('promotionalText') or '')} "
                      f"supportUrl={la.get('supportUrl')!r} marketingUrl={la.get('marketingUrl')!r} "
                      f"whatsNewLen={len(la.get('whatsNew') or '')}")

    # ---- subscriptions + review screenshots ----
    groups, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    print(f"\nSUBSCRIPTION GROUPS: {len(groups)}")
    for g in groups:
        subs, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions", params={"limit": 50})
        for s in subs:
            a = s["attributes"]
            st, shot = c.request("GET", f"/v1/subscriptions/{s['id']}/appStoreReviewScreenshot")
            if st == 200 and shot.get("data"):
                sa = shot["data"]["attributes"]
                print(f"  sub {a.get('productId')} state={a.get('state')} reviewScreenshot: EXISTS "
                      f"fileName={sa.get('fileName')} fileSize={sa.get('fileSize')} assetState={sa.get('assetState')}")
            else:
                print(f"  sub {a.get('productId')} state={a.get('state')} reviewScreenshot: NONE (GET HTTP {st})")

    # ---- app privacy probes ----
    print("\nAPP PRIVACY PROBES:")
    probes = [
        f"/v1/apps/{app_id}/appDataUsages",
        f"/v2/apps/{app_id}/appDataUsages",
        f"/v1/apps/{app_id}/appPrivacyState",
        f"/v1/appDataUsages",
    ]
    for p in probes:
        st, d = c.request("GET", p, params={"limit": 5})
        n = len(d.get("data", [])) if isinstance(d, dict) else "?"
        print(f"  GET {p}: HTTP {st} items={n}{brief_errors(d) if st >= 300 else ''}")
        if st == 200 and d.get("data"):
            for item in d["data"][:5]:
                print(f"    {json.dumps(item.get('attributes', {}), ensure_ascii=False)[:300]}")

    # ---- builds ----
    builds, _, _ = c.get_all(f"/v1/apps/{app_id}/builds",
                             params={"limit": 5, "sort": "-uploadedDate"})
    print(f"\nLATEST BUILDS:")
    for b in builds:
        a = b["attributes"]
        print(f"  build version={a.get('version')} processingState={a.get('processingState')} "
              f"expired={a.get('expired')} uploaded={a.get('uploadedDate')} id={b['id']}")

    print("\nRESULT: inspect done (read-only)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

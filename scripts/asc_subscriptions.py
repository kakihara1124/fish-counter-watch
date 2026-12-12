#!/usr/bin/env python3
"""App Store Connect subscription setup for Fish Counter Watch.

Idempotent: lists existing groups/subscriptions/localizations/prices first
and only creates what is missing. Modes:
  check  - read-only listing (GET only)
  create - create missing group, subscriptions, localizations,
           JPN availability and JPN prices

Auth: ES256 JWT generated exactly like .github/workflows/check-build.yml
(openssl signing + DER -> raw R||S conversion). The token and the private
key are never printed.
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (path to .p8 file)
"""
import argparse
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
GROUP_REFERENCE_NAME = "Fish Counter Watch Plans"
GROUP_LOCALE = "ja"
GROUP_DISPLAY_NAME = "有料プラン"

PRODUCTS = [
    {
        "productId": "com.kakihara1124.fishcounterwatch.pro.yearly",
        "name": "Pro Yearly",
        "period": "ONE_YEAR",
        "level": 1,
        "jpn_price": "1500",
        "display_name": "プロ（年額）",
        "description": "分析フルセット／潮汐・月齢／サイズ記録／CSV書き出し",
    },
    {
        "productId": "com.kakihara1124.fishcounterwatch.standard.yearly",
        "name": "Standard Yearly",
        "period": "ONE_YEAR",
        "level": 2,
        "jpn_price": "500",
        "display_name": "スタンダード（年額）",
        "description": "魚種無制限／履歴無制限／上限アラート／夜間モード",
    },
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
        while True:
            status, data = self.request("GET", path, params=url_params)
            if status >= 300 or data.get("errors"):
                report_errors(f"GET {path}", status, data)
                return items, False
            items.extend(data.get("data", []))
            nxt = (data.get("links") or {}).get("next")
            if not nxt:
                return items, True
            # links.next is a full URL; re-issue against its query string
            parsed = urllib.parse.urlparse(nxt)
            path = parsed.path.replace("/v1", "", 1) if parsed.path.startswith("/v1/") else parsed.path
            # Keep version prefix handling simple: use absolute path from URL
            path = parsed.path
            if path.startswith("/v1/") or path.startswith("/v2/"):
                path = path[3:]
            url_params = dict(urllib.parse.parse_qsl(parsed.query))


def report_errors(label, status, data):
    errs = data.get("errors") or []
    if not errs:
        print(f"  !! {label}: HTTP {status} (no error details in body)")
        failures.append(f"{label}: HTTP {status}")
        return
    for e in errs:
        msg = f"{label}: HTTP {status} code={e.get('code')} title={e.get('title')} detail={e.get('detail')}"
        print(f"  !! {msg}")
        failures.append(msg)


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def post(client, label, path, rtype, attributes, relationships):
    body = {"data": {"type": rtype, "attributes": attributes, "relationships": relationships}}
    status, data = client.request("POST", path, body=body)
    if status in (200, 201) and data.get("data"):
        print(f"  CREATED {label}: id={data['data']['id']}")
        return data["data"]
    report_errors(f"POST {label}", status, data)
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["check", "create"], required=True)
    args = ap.parse_args()
    create = args.mode == "create"
    print(f"Mode: {args.mode}")

    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        print("RESULT: FAILED to find app")
        return 1
    app = data["data"][0]
    app_id = app["id"]
    print(f"App: name={app['attributes'].get('name')} bundleId={app['attributes'].get('bundleId')} id={app_id}")

    groups, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 200})
    print(f"Existing subscription groups: {len(groups)}")
    for g in groups:
        print(f"  group id={g['id']} referenceName={g['attributes'].get('referenceName')}")
    group = next((g for g in groups if g["attributes"].get("referenceName") == GROUP_REFERENCE_NAME), None)

    if group is None:
        if not create:
            print(f"Group '{GROUP_REFERENCE_NAME}': NOT FOUND (check mode, nothing created)")
        else:
            group = post(c, "subscriptionGroup", "/v1/subscriptionGroups", "subscriptionGroups",
                         {"referenceName": GROUP_REFERENCE_NAME}, {"app": rel("apps", app_id)})
    else:
        print(f"Group '{GROUP_REFERENCE_NAME}': EXISTS id={group['id']} (skip create)")

    if group is None:
        print("RESULT: group unavailable, cannot continue with subscriptions")
        return 1 if create else 0
    group_id = group["id"]

    # --- group localization (ja display name) ---
    glocs, _ = c.get_all(f"/v1/subscriptionGroups/{group_id}/subscriptionGroupLocalizations", params={"limit": 200})
    print(f"Group localizations: {[(l['attributes'].get('locale'), l['attributes'].get('name')) for l in glocs]}")
    if any(l["attributes"].get("locale") in (GROUP_LOCALE, "ja_JP") for l in glocs):
        print("Group localization ja: EXISTS (skip)")
    elif create:
        created = post(c, "subscriptionGroupLocalization (v2)", "/v2/subscriptionGroupLocalizations",
                       "subscriptionGroupLocalizations",
                       {"locale": GROUP_LOCALE, "name": GROUP_DISPLAY_NAME},
                       {"subscriptionGroup": rel("subscriptionGroups", group_id)})
        if created is None:
            print("  -> retrying group localization via v1 endpoint")
            post(c, "subscriptionGroupLocalization (v1)", "/v1/subscriptionGroupLocalizations",
                 "subscriptionGroupLocalizations",
                 {"locale": GROUP_LOCALE, "name": GROUP_DISPLAY_NAME},
                 {"subscriptionGroup": rel("subscriptionGroups", group_id)})
    else:
        print("Group localization ja: MISSING (check mode)")

    # --- subscriptions ---
    subs, _ = c.get_all(f"/v1/subscriptionGroups/{group_id}/subscriptions", params={"limit": 200})
    print(f"Existing subscriptions in group: {len(subs)}")
    for s in subs:
        a = s["attributes"]
        print(f"  sub id={s['id']} productId={a.get('productId')} name={a.get('name')} state={a.get('state')} groupLevel={a.get('groupLevel')} familySharable={a.get('familySharable')}")

    for p in PRODUCTS:
        sub = next((s for s in subs if s["attributes"].get("productId") == p["productId"]), None)
        if sub is None:
            if not create:
                print(f"Subscription {p['productId']}: NOT FOUND (check mode)")
                continue
            sub = post(c, f"subscription {p['productId']}", "/v1/subscriptions", "subscriptions",
                       {"name": p["name"], "productId": p["productId"], "subscriptionPeriod": p["period"],
                        "groupLevel": p["level"], "familySharable": True},
                       {"group": rel("subscriptionGroups", group_id)})
            if sub is None:
                continue
        else:
            print(f"Subscription {p['productId']}: EXISTS id={sub['id']} state={sub['attributes'].get('state')} (skip create)")
        sub_id = sub["id"]

        # localization
        locs, _ = c.get_all(f"/v1/subscriptions/{sub_id}/subscriptionLocalizations", params={"limit": 200})
        print(f"  localizations: {[(l['attributes'].get('locale'), l['attributes'].get('name')) for l in locs]}")
        if any(l["attributes"].get("locale") in (GROUP_LOCALE, "ja_JP") for l in locs):
            print("  localization ja: EXISTS (skip)")
        elif create:
            created = post(c, f"subscriptionLocalization (v2) {p['productId']}", "/v2/subscriptionLocalizations",
                           "subscriptionLocalizations",
                           {"locale": GROUP_LOCALE, "name": p["display_name"], "description": p["description"]},
                           {"subscription": rel("subscriptions", sub_id)})
            if created is None:
                print("  -> retrying subscription localization via v1 endpoint")
                post(c, f"subscriptionLocalization (v1) {p['productId']}", "/v1/subscriptionLocalizations",
                     "subscriptionLocalizations",
                     {"locale": GROUP_LOCALE, "name": p["display_name"], "description": p["description"]},
                     {"subscription": rel("subscriptions", sub_id)})
        else:
            print("  localization ja: MISSING (check mode)")

        # existing prices
        prices, _ = c.get_all(f"/v1/subscriptions/{sub_id}/prices", params={"limit": 200, "include": "territory"})
        priced_territories = []
        for pr in prices:
            t = ((pr.get("relationships") or {}).get("territory") or {}).get("data") or {}
            priced_territories.append(t.get("id"))
        print(f"  priced territories: {priced_territories}")
        if "JPN" in priced_territories:
            print("  JPN price: EXISTS (skip)")
            continue
        if not create:
            print("  JPN price: MISSING (check mode)")
            continue

        # availability (JPN) MUST be set before pricing
        st, avail = c.request("GET", f"/v1/subscriptions/{sub_id}/subscriptionAvailability")
        if st == 200 and avail.get("data"):
            print(f"  availability: EXISTS id={avail['data']['id']} (skip)")
        else:
            print(f"  availability: not set (GET HTTP {st}); creating with JPN only")
            post(c, f"subscriptionAvailability {p['productId']}", "/v1/subscriptionAvailabilities",
                 "subscriptionAvailabilities",
                 {"availableInNewTerritories": False},
                 {"subscription": rel("subscriptions", sub_id),
                  "availableTerritories": {"data": [{"type": "territories", "id": "JPN"}]}})

        # JPN price point lookup
        points, ok = c.get_all(f"/v1/subscriptions/{sub_id}/pricePoints",
                               params={"filter[territory]": "JPN", "limit": 200})
        target = None
        for pp in points:
            try:
                if float(pp["attributes"].get("customerPrice")) == float(p["jpn_price"]):
                    target = pp
                    break
            except (TypeError, ValueError):
                pass
        if target is None:
            msg = f"pricePoints JPN: no point matching customerPrice={p['jpn_price']} (found {len(points)} points)"
            print(f"  !! {msg}")
            failures.append(msg)
            continue
        print(f"  JPN price point found: customerPrice={target['attributes'].get('customerPrice')}")
        post(c, f"subscriptionPrice JPN {p['productId']}", "/v1/subscriptionPrices", "subscriptionPrices",
             {},
             {"subscription": rel("subscriptions", sub_id),
              "subscriptionPricePoint": rel("subscriptionPricePoints", target["id"]),
              "territory": rel("territories", "JPN")})

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
    else:
        print("No API errors recorded.")
    print(f"RESULT: mode={args.mode} done")
    # In create mode, failures mean partial success; surface via exit code
    return 1 if (create and failures) else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Give both Fish Counter Watch subscriptions upfront prices in every
territory, using Apple's own equalized price points derived from the
existing JPN price (Pro JPY 1,500 / Standard JPY 500).

Why: in the versioned submission model, a subscriptionVersion cannot be
added to a review submission while upfront pricing is missing for any
territory (STATE_ERROR.IAP_SUBMISSION_NOT_ALLOWED_MISSING_PRICING_DATA).
Only JPN was priced when the subscriptions were created.

Idempotent: territories that already have a price are skipped.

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

    def request(self, method, path, params=None, body=None, retries=3):
        url = BASE + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        data = json.dumps(body).encode() if body is not None else None
        for attempt in range(retries + 1):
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
                if e.code == 429 and attempt < retries:
                    wait = 5 * (attempt + 1)
                    print(f"  .. 429 rate limited, waiting {wait}s")
                    time.sleep(wait)
                    continue
                return e.code, parsed

    def get_all(self, path, params=None):
        items, included, url_params = [], [], dict(params or {})
        while True:
            status, data = self.request("GET", path, params=url_params)
            if status >= 300 or data.get("errors"):
                return items, included, status, data
            items.extend(data.get("data", []))
            included.extend(data.get("included", []))
            nxt = (data.get("links") or {}).get("next")
            if not nxt:
                return items, included, status, data
            parsed = urllib.parse.urlparse(nxt)
            path = parsed.path
            url_params = dict(urllib.parse.parse_qsl(parsed.query))


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


def price_territory_and_point(price, included):
    terr = ((price.get("relationships") or {}).get("territory") or {}).get("data") or {}
    point = ((price.get("relationships") or {}).get("subscriptionPricePoint") or {}).get("data") or {}
    return terr.get("id"), point.get("id")


def fix_subscription(c, sub):
    pid = sub["attributes"].get("productId")
    sid = sub["id"]
    print(f"==== {pid} (id={sid}) state={sub['attributes'].get('state')}")

    prices, included, st, raw = c.get_all(
        f"/v1/subscriptions/{sid}/prices",
        params={"limit": 200, "include": "territory,subscriptionPricePoint"})
    if st >= 300:
        print(f"  !! GET prices failed HTTP {st}: {json.dumps(raw, ensure_ascii=False)[:1000]}")
        failures.append(f"{pid}: GET prices HTTP {st}")
        return
    priced = {}
    base_point_id = None
    for p in prices:
        terr, point_id = price_territory_and_point(p, included)
        if terr:
            priced[terr] = point_id
        if terr == "JPN":
            # Prefer the price with no startDate (the immediate/current one).
            if base_point_id is None or p["attributes"].get("startDate") is None:
                base_point_id = point_id
    print(f"  priced territories before: {len(priced)} (JPN point={base_point_id})")
    if base_point_id is None:
        print("  !! no JPN price found; cannot derive equalizations")
        failures.append(f"{pid}: no JPN base price")
        return

    eq_points, eq_included, st, raw = c.get_all(
        f"/v1/subscriptionPricePoints/{base_point_id}/equalizations",
        params={"limit": 200, "include": "territory"})
    if st >= 300:
        print(f"  !! GET equalizations failed HTTP {st}: {json.dumps(raw, ensure_ascii=False)[:1000]}")
        failures.append(f"{pid}: GET equalizations HTTP {st}")
        return
    eq_map = {}
    for pt in eq_points:
        terr = ((pt.get("relationships") or {}).get("territory") or {}).get("data") or {}
        if terr.get("id"):
            eq_map[terr["id"]] = pt["id"]
    print(f"  equalized points available: {len(eq_map)}")

    created, skipped = 0, 0
    for terr, point_id in sorted(eq_map.items()):
        if terr in priced:
            skipped += 1
            continue
        body = {"data": {"type": "subscriptionPrices",
                         "attributes": {"startDate": None},
                         "relationships": {
                             "subscription": rel("subscriptions", sid),
                             "territory": rel("territories", terr),
                             "subscriptionPricePoint": rel("subscriptionPricePoints", point_id)}}}
        st, resp = c.request("POST", "/v1/subscriptionPrices", body=body)
        if st == 201 and resp.get("data"):
            created += 1
        else:
            errs = resp.get("errors") or [{}]
            e0 = errs[0]
            print(f"  !! POST price {terr}: HTTP {st} code={e0.get('code')} detail={e0.get('detail')}")
            failures.append(f"{pid}: price {terr} HTTP {st} {e0.get('code')}")
        time.sleep(0.15)
    print(f"  created={created} alreadyPriced={skipped}")

    prices2, _, st, _ = c.get_all(
        f"/v1/subscriptions/{sid}/prices",
        params={"limit": 200, "include": "territory"})
    terrs2 = set()
    for p in prices2:
        terr, _ = price_territory_and_point(p, [])
        if terr:
            terrs2.add(terr)
    print(f"  priced territories after: {len(terrs2)}")
    st, schk = c.request("GET", f"/v1/subscriptions/{sid}")
    if st == 200 and schk.get("data"):
        print(f"  subscription state after: {schk['data']['attributes'].get('state')}")


def main():
    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        print(f"GET apps failed: HTTP {status}")
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    subs_by_pid = {}
    groups, _, _, _ = c.get_all(f"/v1/apps/{app_id}/subscriptionGroups", params={"limit": 50})
    for g in groups:
        subs, _, _, _ = c.get_all(f"/v1/subscriptionGroups/{g['id']}/subscriptions",
                                  params={"limit": 50})
        for s in subs:
            subs_by_pid[s["attributes"].get("productId")] = s
    for pid in SUB_PRODUCT_IDS:
        s = subs_by_pid.get(pid)
        if s is None:
            print(f"subscription not found: {pid}")
            failures.append(f"{pid}: not found")
            continue
        fix_subscription(c, s)

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures[:40]:
            print(f"  - {f}")
        print("RESULT: pricing fix finished WITH FAILURES")
        return 1
    print("RESULT: pricing fix completed")
    return 0


if __name__ == "__main__":
    sys.exit(main())

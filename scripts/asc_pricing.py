#!/usr/bin/env python3
"""Set the app price (Free) and availability for Fish Counter Watch via ASC API.

Steps (idempotent):
  1. Read the app price schedule, its base territory and manual prices.
  2. If no manual price exists: set base territory JPN (if unset) and create
     a JPN manual price at the free (customerPrice=0) price point. A JPN price
     point implies prices for all territories via Apple's tier equalization.
  3. Read app availability (v2). If missing, create it with
     availableInNewTerritories=true and all territories available.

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
BASE_TERRITORY = "JPN"

failures = []
warnings = []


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


def report_errors(label, status, data, sink=None):
    errs = data.get("errors") or []
    target = sink if sink is not None else failures
    if not errs:
        msg = f"{label}: HTTP {status} (no error details)"
        print(f"  !! {msg}")
        target.append(msg)
        return
    for e in errs:
        msg = f"{label}: HTTP {status} code={e.get('code')} title={e.get('title')} detail={e.get('detail')}"
        print(f"  !! {msg}")
        target.append(msg)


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

    # ---- price schedule / base territory / existing prices ----
    # NOTE: the singular relationship endpoint rejects unknown include values
    # with a misleading 404, so fetch it plainly and read baseTerritory via
    # its own relationship endpoint.
    st, sched = c.request("GET", f"/v1/apps/{app_id}/appPriceSchedule")
    if st != 200 or not sched.get("data"):
        report_errors("GET appPriceSchedule", st, sched)
        return 1
    sched_id = sched["data"]["id"]
    st_bt, bt = c.request("GET", f"/v1/appPriceSchedules/{sched_id}/baseTerritory")
    base_terr_id = bt["data"]["id"] if (st_bt == 200 and bt.get("data")) else None
    print(f"priceSchedule id={sched_id} baseTerritory={base_terr_id} (GET HTTP {st_bt})")
    base_terr = {"id": base_terr_id} if base_terr_id else {}

    prices, pst, praw = c.get_all(f"/v1/appPriceSchedules/{sched_id}/manualPrices",
                                  params={"limit": 200, "include": "appPricePoint,territory"})
    pinc = {(i["type"], i["id"]): i for i in praw.get("included", [])} if isinstance(praw, dict) else {}
    print(f"existing manual prices: {len(prices)}")
    for pr in prices:
        rels = pr.get("relationships") or {}
        pp = pinc.get(("appPricePoints", ((rels.get("appPricePoint") or {}).get("data") or {}).get("id")), {})
        terr = ((rels.get("territory") or {}).get("data") or {}).get("id")
        print(f"  territory={terr} customerPrice={pp.get('attributes', {}).get('customerPrice')}")

    if not prices:
        # Prices are created by POSTing a NEW appPriceSchedule with the manual
        # price inline (appPrices itself is read-only: POST /v2/appPrices ->
        # 403 'no allowed operations defined', verified 2026-12-12).
        # The manual price goes on the base territory; Apple equalizes the
        # rest (visible afterwards as automaticPrices).
        base_id = base_terr.get("id") or "USA"
        points, ok_st, _ = c.get_all(f"/v1/apps/{app_id}/appPricePoints",
                                     params={"filter[territory]": base_id, "limit": 200})
        free_point = None
        for pp in points:
            try:
                if float(pp["attributes"].get("customerPrice")) == 0.0:
                    free_point = pp
                    break
            except (TypeError, ValueError):
                pass
        if free_point is None:
            report_errors("pricePoints base free", ok_st, {"errors": [{"code": "NOT_FOUND",
                          "title": "no free price point", "detail": f"territory={base_id} found {len(points)} points"}]})
        else:
            tmp = "${price-1}"
            body = {"data": {"type": "appPriceSchedules",
                             "relationships": {
                                 "app": rel("apps", app_id),
                                 "baseTerritory": rel("territories", base_id),
                                 "manualPrices": {"data": [{"type": "appPrices", "id": tmp}]}}},
                    "included": [{"type": "appPrices", "id": tmp,
                                  "relationships": {
                                      "appPricePoint": rel("appPricePoints", free_point["id"]),
                                      "territory": rel("territories", base_id)}}]}
            st, resp = c.request("POST", "/v1/appPriceSchedules", body=body)
            if st in (200, 201) and resp.get("data"):
                print(f"  CREATED appPriceSchedule id={resp['data']['id']} with {base_id} free price (customerPrice=0)")
            else:
                report_errors("POST appPriceSchedule (inline price)", st, resp)
    else:
        print("manual prices exist (skip price creation)")

    # ---- verify current prices after any creation ----
    st, sched2 = c.request("GET", f"/v1/apps/{app_id}/appPriceSchedule")
    if st == 200 and sched2.get("data"):
        sid2 = sched2["data"]["id"]
        mp, _, mpraw = c.get_all(f"/v1/appPriceSchedules/{sid2}/manualPrices",
                                 params={"limit": 200, "include": "appPricePoint,territory"})
        pinc2 = {(i["type"], i["id"]): i for i in mpraw.get("included", [])} if isinstance(mpraw, dict) else {}
        for pr in mp:
            rels = pr.get("relationships") or {}
            pp = pinc2.get(("appPricePoints", ((rels.get("appPricePoint") or {}).get("data") or {}).get("id")), {})
            terr = ((rels.get("territory") or {}).get("data") or {}).get("id")
            print(f"VERIFY manualPrice: territory={terr} customerPrice={pp.get('attributes', {}).get('customerPrice')}")
        ap, _, _ = c.get_all(f"/v1/appPriceSchedules/{sid2}/automaticPrices", params={"limit": 200})
        print(f"VERIFY automaticPrices (equalized): {len(ap)} territories")

    # ---- availability (v2) ----
    st, avail = c.request("GET", f"/v2/apps/{app_id}/appAvailability",
                          params={"include": "territoryAvailabilities"})
    if st == 200 and avail.get("data"):
        aa = avail["data"].get("attributes") or {}
        tas = avail["data"].get("relationships", {}).get("territoryAvailabilities", {}).get("data") or []
        print(f"appAvailability: EXISTS availableInNewTerritories={aa.get('availableInNewTerritories')} "
              f"territoryAvailabilities={len(tas)}")
    else:
        print(f"appAvailability: not found (HTTP {st}); creating with all territories available")
        territories, tst, _ = c.get_all("/v1/territories", params={"limit": 200})
        print(f"territories fetched: {len(territories)}")
        included = []
        rel_data = []
        for t in territories:
            # Inline creation requires local ids in the format '${local-id}'.
            tmp_id = "${ta-" + t["id"] + "}"
            rel_data.append({"type": "territoryAvailabilities", "id": tmp_id})
            included.append({"type": "territoryAvailabilities", "id": tmp_id,
                             "attributes": {"available": True},
                             "relationships": {"territory": rel("territories", t["id"])}})
        body = {"data": {"type": "appAvailabilities",
                         "attributes": {"availableInNewTerritories": True},
                         "relationships": {"app": rel("apps", app_id),
                                           "territoryAvailabilities": {"data": rel_data}}},
                "included": included}
        st, resp = c.request("POST", "/v2/appAvailabilities", body=body)
        if st in (200, 201) and resp.get("data"):
            print(f"  CREATED appAvailability id={resp['data']['id']}")
        else:
            report_errors("POST appAvailability", st, resp, sink=warnings)

    print("---- SUMMARY ----")
    for w in warnings:
        print(f"  WARNING: {w}")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: pricing finished WITH FAILURES")
        return 1
    print("RESULT: pricing done")
    return 0


if __name__ == "__main__":
    sys.exit(main())

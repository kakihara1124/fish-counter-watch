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
        if not base_terr.get("id"):
            body = {"data": {"type": "appPriceSchedules", "id": sched_id,
                             "relationships": {"baseTerritory": rel("territories", BASE_TERRITORY)}}}
            st, resp = c.request("PATCH", f"/v1/appPriceSchedules/{sched_id}", body=body)
            if st == 200:
                print(f"  baseTerritory set to {BASE_TERRITORY}")
            else:
                report_errors("PATCH baseTerritory", st, resp)
        # free price point for JPN
        points, ok_st, _ = c.get_all(f"/v1/apps/{app_id}/appPricePoints",
                                     params={"filter[territory]": BASE_TERRITORY, "limit": 200})
        free_point = None
        for pp in points:
            try:
                if float(pp["attributes"].get("customerPrice")) == 0.0:
                    free_point = pp
                    break
            except (TypeError, ValueError):
                pass
        if free_point is None:
            report_errors("pricePoints JPN free", ok_st, {"errors": [{"code": "NOT_FOUND",
                          "title": "no free price point", "detail": f"found {len(points)} points"}]})
        else:
            # Probe candidate create paths with an intentionally incomplete
            # body: a defined path answers with entity errors (409/422),
            # an undefined path with a PATH/NOT_FOUND error.
            probe_body = {"data": {"type": "appPrices", "attributes": {},
                                   "relationships": {
                                       "appPriceSchedule": rel("appPriceSchedules", sched_id),
                                       "appPricePoint": rel("appPricePoints", free_point["id"]),
                                       "territory": rel("territories", BASE_TERRITORY)}}}
            created = False
            for path in ("/v1/appPrices", "/v2/appPrices"):
                st, resp = c.request("POST", path, body=probe_body)
                if st in (200, 201) and resp.get("data"):
                    print(f"  CREATED appPrice via {path}: JPN free (customerPrice=0) id={resp['data']['id']}")
                    created = True
                    break
                errs = resp.get("errors") or [{}]
                codes = ",".join(e.get("code") or "?" for e in errs)
                print(f"  POST {path}: HTTP {st} codes={codes} detail={errs[0].get('detail')}")
                if "PATH" not in codes and "NOT_FOUND" not in codes:
                    # path exists but the body was rejected for another reason
                    report_errors(f"POST appPrice via {path}", st, resp)
                    created = True  # do not try further paths; error recorded
                    break
            if not created and not failures:
                report_errors("POST appPrice (all candidate paths)", 404,
                              {"errors": [{"code": "NOT_FOUND", "title": "no create path",
                                           "detail": "neither /v1/appPrices nor /v2/appPrices accepted the create"}]})
    else:
        print("manual prices exist (skip price creation)")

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

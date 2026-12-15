#!/usr/bin/env python3
"""Apply App Store metadata (Japanese) for Fish Counter Watch via ASC API.

Idempotent PATCHes:
  - appInfoLocalization (ja): name / subtitle / privacyPolicyUrl
  - appInfo: primary category SPORTS, secondary UTILITIES
  - ageRatingDeclaration: every answered item -> NONE / false (no content)
  - appStoreVersionLocalization (ja): description / keywords /
    promotionalText / supportUrl
Also probes (read-only, logged): app availability v2, app price schedule.

Text sources: ~/workspace/fishing-counter-app/store-metadata-draft.md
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

APP_NAME_JA = "フィッシュカウンター Watch"
SUBTITLE_JA = "Apple Watchで数える釣果カウンター"
PRIVACY_POLICY_URL = "https://kakihara1124.github.io/fish-counter-watch/privacy-policy.html"
SUPPORT_URL = "https://kakihara1124.github.io/fish-counter-watch/support.html"

DESCRIPTION_JA = """釣れた瞬間、Apple Watchをタップするだけ。

Fish Counter Watchは、Apple Watchで釣果を数えるためのアプリです。魚がネットに入った瞬間、画面を見なくても大きなボタンと振動で+1。竿を置く必要はありません。

■ 釣り場では、とにかくシンプルに
・画面ほぼ全体が+1ボタン。濡れた手でも、連発する時合いでも押せます
・魚種ごとにゼロからカウント。魚種の切替はボタン1つから全魚種リストへ
・文字盤のコンプリケーションで、今の数がいつでも見えます
・キープ上限を設定すれば、上限に近づいたらお知らせ。リリースした分も区別して数えられます
・夜間モードで、暗い堤防でも眩しくありません
・沖でも大丈夫。カウントと保存は完全オフラインで動きます

■ 家では、本格的な振り返りを
・釣行履歴はiPhoneに自動で貯まります（日時・場所・魚種別の内訳・サイズ）
・場所はGPSで自動記録。場所名は後からゆっくり付けられます
・釣果の共有画像を作って、同行者やSNSへ

■ 潮と実績の分析（Pro）
潮まわり、時間帯、場所——あなたの釣果データを条件ごとに集計して並べます。
このアプリは「釣れる日」を予測したり断定したりはしません。代わりに、あなたの実績そのものを事実として提示します。考察して、次の一手を決めるのはあなたです。データが貯まるほど、あなただけの傾向が見えてきます。

■ プラン
・フリー: 魚種1つまで／履歴30日まで
・スタンダード（年¥500）: 魚種・履歴が無制限／キープ上限アラート／夜間モード
・プロ（年¥1,500）: 分析フルセット／潮汐・月齢／サイズ記録／CSV書き出し

全員プロからスタートし、最初の1ヶ月は無料（課金登録も不要です）。1ヶ月後に続けるプランを選んでください。選ばなければ、課金されることなくフリープランへ移行します。

データはあなたの端末とiCloudの中だけに保存されます。サーバーには送りません。

利用規約（EULA）: https://www.apple.com/legal/internet-services/itunes/dev/stdeula"""

KEYWORDS_JA = "釣り,釣果,カウンター,数取り,Apple Watch,魚種別,キープ上限,潮汐,タイドグラフ,釣行記録,船釣り,管理釣り場"

PROMO_JA = "釣れた瞬間にWatchをタップするだけ。画面を見なくても数えられます。潮とあなたの実績を並べて眺める分析機能で、次の一手を自分で考える——そんな釣果カウンターです。"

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


def patch(c, label, path, rtype, rid, attributes=None, relationships=None):
    data_obj = {"type": rtype, "id": rid}
    if attributes:
        data_obj["attributes"] = attributes
    if relationships:
        data_obj["relationships"] = relationships
    status, data = c.request("PATCH", path, body={"data": data_obj})
    if status == 200 and data.get("data"):
        print(f"  PATCHED {label}")
        return data["data"]
    report_errors(f"PATCH {label}", status, data)
    return None


def main():
    # length checks (ASC limits)
    checks = [
        ("name", APP_NAME_JA, 30), ("subtitle", SUBTITLE_JA, 30),
        ("keywords", KEYWORDS_JA, 100), ("promotionalText", PROMO_JA, 170),
        ("description", DESCRIPTION_JA, 4000),
    ]
    for label, text, limit in checks:
        print(f"length {label}: {len(text)} / {limit}")
        if len(text) > limit:
            print(f"RESULT: FAILED length check for {label}")
            return 1

    token = make_jwt(os.environ["ASC_KEY_PATH"])
    c = Client(token)

    status, data = c.request("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE_ID})
    if data.get("errors") or not data.get("data"):
        report_errors("GET apps", status, data)
        return 1
    app_id = data["data"][0]["id"]
    print(f"App id={app_id}")

    # ---- app info (editable) ----
    infos, st, raw = c.get_all(f"/v1/apps/{app_id}/appInfos",
                                params={"limit": 50, "include": "appInfoLocalizations"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    info = next((i for i in infos if i["attributes"].get("appStoreState") != "READY_FOR_SALE"), None)
    if info is None:
        print("RESULT: FAILED no editable appInfo")
        return 1
    info_id = info["id"]
    print(f"appInfo id={info_id} state={info['attributes'].get('appStoreState')}")

    loc = None
    for d in ((info.get("relationships") or {}).get("appInfoLocalizations") or {}).get("data") or []:
        cand = included.get(("appInfoLocalizations", d["id"]))
        if cand and cand["attributes"].get("locale") == "ja":
            loc = cand
    if loc is None:
        print("RESULT: FAILED no ja appInfoLocalization")
        return 1
    patch(c, "appInfoLocalization ja (name/subtitle/privacyPolicyUrl)",
          f"/v1/appInfoLocalizations/{loc['id']}", "appInfoLocalizations", loc["id"],
          attributes={"name": APP_NAME_JA, "subtitle": SUBTITLE_JA, "privacyPolicyUrl": PRIVACY_POLICY_URL})

    patch(c, "appInfo categories (primary=SPORTS, secondary=UTILITIES)",
          f"/v1/appInfos/{info_id}", "appInfos", info_id,
          relationships={
              "primaryCategory": {"data": {"type": "appCategories", "id": "SPORTS"}},
              "secondaryCategory": {"data": {"type": "appCategories", "id": "UTILITIES"}},
          })

    # ---- age rating declaration: answer every question NONE / false ----
    # The current questionnaire requires ALL question attributes in one PATCH
    # (verified 2026-12-12: partial PATCH -> 409 ATTRIBUTE.REQUIRED).
    # Lists below match the keys the API actually returns for this app.
    # Non-question keys are never sent: the override pair (mutually exclusive),
    # kidsAgeBand, regional rating fields (grac/korea), developerAgeRatingInfoUrl.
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
    st, ard = c.request("GET", f"/v1/appInfos/{info_id}/ageRatingDeclaration")
    if st == 200 and ard.get("data"):
        ard_id = ard["data"]["id"]
        attrs = ard["data"].get("attributes") or {}
        new_attrs = {}
        for k in ENUM_QUESTIONS:
            if k in attrs:
                new_attrs[k] = "NONE"
        for k in BOOL_QUESTIONS:
            if k in attrs:
                new_attrs[k] = False
        print(f"  ageRatingDeclaration id={ard_id}: answering {len(new_attrs)} questions NONE/false")
        # The API validates one problem at a time; adapt and retry:
        # ATTRIBUTE.TYPE naming an attribute -> flip NONE <-> false for it.
        # ATTRIBUTE.REQUIRED naming an attribute -> add it (default false,
        # flipped later if the API says it expects a string).
        import re
        for attempt in range(12):
            body = {"data": {"type": "ageRatingDeclarations", "id": ard_id, "attributes": new_attrs}}
            st2, resp = c.request("PATCH", f"/v1/ageRatingDeclarations/{ard_id}", body=body)
            if st2 == 200 and resp.get("data"):
                print(f"  PATCHED ageRatingDeclaration (attempt {attempt + 1})")
                break
            adapted = False
            for e in resp.get("errors") or []:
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
                    if key not in new_attrs:
                        new_attrs[key] = False
                        print(f"    adapt: added required {key}=False")
                        adapted = True
            if not adapted:
                report_errors("PATCH ageRatingDeclaration", st2, resp)
                break
        else:
            failures.append("PATCH ageRatingDeclaration: adaptation did not converge")

    # ---- app store version (editable) localization ja ----
    versions, st, raw = c.get_all(f"/v1/apps/{app_id}/appStoreVersions",
                                  params={"limit": 50, "include": "appStoreVersionLocalizations"})
    included = {(i["type"], i["id"]): i for i in raw.get("included", [])} if isinstance(raw, dict) else {}
    version = next((v for v in versions if v["attributes"].get("appStoreState") == "PREPARE_FOR_SUBMISSION"), None)
    if version is None:
        print("RESULT: FAILED no editable appStoreVersion")
        return 1
    print(f"version id={version['id']} versionString={version['attributes'].get('versionString')}")
    vloc = None
    for d in ((version.get("relationships") or {}).get("appStoreVersionLocalizations") or {}).get("data") or []:
        cand = included.get(("appStoreVersionLocalizations", d["id"]))
        if cand and cand["attributes"].get("locale") == "ja":
            vloc = cand
    if vloc is None:
        print("RESULT: FAILED no ja appStoreVersionLocalization")
        return 1
    patch(c, "appStoreVersionLocalization ja (description/keywords/promo/supportUrl)",
          f"/v1/appStoreVersionLocalizations/{vloc['id']}", "appStoreVersionLocalizations", vloc["id"],
          attributes={"description": DESCRIPTION_JA, "keywords": KEYWORDS_JA,
                      "promotionalText": PROMO_JA, "supportUrl": SUPPORT_URL})

    # ---- probes (read-only): availability & price schedule ----
    st, avail = c.request("GET", f"/v2/apps/{app_id}/appAvailability")
    if st == 200 and avail.get("data"):
        aa = avail["data"].get("attributes") or {}
        print(f"PROBE appAvailability v2: availableInNewTerritories={aa.get('availableInNewTerritories')}")
    else:
        print(f"PROBE appAvailability v2: HTTP {st} (not set or not readable)")
    st, sched = c.request("GET", f"/v1/apps/{app_id}/appPriceSchedule")
    if st == 200 and sched.get("data"):
        print(f"PROBE appPriceSchedule: EXISTS id={sched['data']['id']}")
        prices, pst, praw = c.get_all(f"/v1/appPriceSchedules/{app_id}/manualPrices",
                                      params={"limit": 200, "include": "appPricePoint,territory"})
        pinc = {(i["type"], i["id"]): i for i in praw.get("included", [])} if isinstance(praw, dict) else {}
        if not prices:
            print("PROBE manualPrices: NONE (no price set)")
        for pr in prices:
            rels = pr.get("relationships") or {}
            pp = pinc.get(("appPricePoints", ((rels.get("appPricePoint") or {}).get("data") or {}).get("id")), {})
            terr = ((rels.get("territory") or {}).get("data") or {}).get("id")
            print(f"PROBE manualPrice: territory={terr} customerPrice={pp.get('attributes', {}).get('customerPrice')} "
                  f"startDate={pr.get('attributes', {}).get('startDate')}")

    print("---- SUMMARY ----")
    if failures:
        print(f"FAILURES ({len(failures)}):")
        for f in failures:
            print(f"  - {f}")
        print("RESULT: metadata apply finished WITH FAILURES")
        return 1
    print("No API errors recorded.")
    print("RESULT: metadata apply done")
    return 0


if __name__ == "__main__":
    sys.exit(main())

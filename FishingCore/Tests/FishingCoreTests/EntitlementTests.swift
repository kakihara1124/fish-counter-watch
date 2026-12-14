import XCTest
@testable import FishingCore

/// 課金まわり（技術設計書 §5）の純ロジックのテスト。
///
/// 対象:
/// - `EntitlementService`: 有効プラン判定（max方式: 解放期間中は
///   max（購入プラン, プロ解放）、終了後は購入プラン or フリー）と
///   購入解決（失効除外・最上位選択）
/// - `FirstLaunchStore`: 初回起動日の解決（ローカル＋ iCloud 控え、
///   再インストール抑止の「古い方を正とする」規則）
/// - `FeatureGate`: フリー境界（魚種は本命1種／履歴30日／上限・夜間は
///   スタンダード以上／分析・サイズ・CSV はプロのみ）
/// - `EntitlementState` の配信ペイロード往復
final class EntitlementTests: XCTestCase {

    /// 基準時刻（2026-12-10 00:00 UTC 相当の固定値）。
    private let t0 = Date(timeIntervalSince1970: 1_765_324_800)
    private var day: TimeInterval { 24 * 3600 }

    private func purchased(_ plan: SubscriptionPlan, expiresInDays: Double?) -> PurchasedSubscription {
        PurchasedSubscription(
            productID: plan == .standard ? SubscriptionProductID.standard : SubscriptionProductID.pro,
            expirationDate: expiresInDays.map { t0.addingTimeInterval($0 * day) }
        )
    }

    // MARK: - 初月解放の期間判定

    func testIntroActiveWithin30Days() {
        XCTAssertTrue(EntitlementService.isIntroActive(firstLaunchDate: t0, now: t0))
        XCTAssertTrue(EntitlementService.isIntroActive(
            firstLaunchDate: t0, now: t0.addingTimeInterval(29 * day)))
        XCTAssertTrue(EntitlementService.isIntroActive(
            firstLaunchDate: t0, now: t0.addingTimeInterval(30 * day - 1)))
    }

    func testIntroExpiresExactlyAt30Days() {
        // 30日ちょうどの瞬間からは期間外（31日目＝フリー。§5.2）。
        XCTAssertFalse(EntitlementService.isIntroActive(
            firstLaunchDate: t0, now: t0.addingTimeInterval(30 * day)))
        XCTAssertFalse(EntitlementService.isIntroActive(
            firstLaunchDate: t0, now: t0.addingTimeInterval(45 * day)))
    }

    func testIntroInactiveWithoutFirstLaunchDate() {
        XCTAssertFalse(EntitlementService.isIntroActive(firstLaunchDate: nil, now: t0))
        XCTAssertNil(EntitlementService.introEndsAt(firstLaunchDate: nil))
    }

    // MARK: - 有効プラン判定（max方式。2026-12-10 決定変更）

    func testEvaluateFallsBackToFreeAfterIntro() {
        let state = EntitlementService.evaluate(
            purchased: nil, firstLaunchDate: t0, now: t0.addingTimeInterval(31 * day))
        XCTAssertEqual(state.plan, .free)
        XCTAssertEqual(state.source, .none)
    }

    func testEvaluateGrantsProDuringIntroWithoutPurchase() {
        let state = EntitlementService.evaluate(
            purchased: nil, firstLaunchDate: t0, now: t0.addingTimeInterval(10 * day))
        XCTAssertEqual(state.plan, .pro)
        XCTAssertEqual(state.source, .introUnlock)
        XCTAssertEqual(state.introEndsAt, t0.addingTimeInterval(30 * day))
        XCTAssertNil(state.purchaseExpiresAt)
    }

    func testEvaluateGrantsProDuringIntroWithStandardPurchase() {
        // max方式: 解放期間中にスタンダードを購入しても、解放が終わるまで
        // プロが有効なまま（購入したのに機能が閉じる体験を避ける）。
        // 由来は解放（introUnlock）だが、購入情報は保持される。
        let state = EntitlementService.evaluate(
            purchased: purchased(.standard, expiresInDays: 365),
            firstLaunchDate: t0, now: t0.addingTimeInterval(5 * day))
        XCTAssertEqual(state.plan, .pro)
        XCTAssertEqual(state.source, .introUnlock)
        XCTAssertEqual(state.introEndsAt, t0.addingTimeInterval(30 * day))
        XCTAssertEqual(state.purchaseExpiresAt, t0.addingTimeInterval(365 * day),
                       "購入情報（次回更新日）は従来どおり保持される")
    }

    func testEvaluateStandardPurchaseAppliesAfterIntroEnds() {
        // 解放が終わった後は、購入済みのスタンダードがそのまま効く。
        let state = EntitlementService.evaluate(
            purchased: purchased(.standard, expiresInDays: 365),
            firstLaunchDate: t0, now: t0.addingTimeInterval(31 * day))
        XCTAssertEqual(state.plan, .standard)
        XCTAssertEqual(state.source, .purchase)
        XCTAssertEqual(state.purchaseExpiresAt, t0.addingTimeInterval(365 * day))
    }

    func testEvaluateStandardPurchaseAppliesExactlyAtIntroEnd() {
        // 境界: 解放終了の瞬間（30日ちょうど）からは購入プランが効く。
        let state = EntitlementService.evaluate(
            purchased: purchased(.standard, expiresInDays: 365),
            firstLaunchDate: t0, now: t0.addingTimeInterval(30 * day))
        XCTAssertEqual(state.plan, .standard)
        XCTAssertEqual(state.source, .purchase)
    }

    func testEvaluateProPurchaseDuringIntroIsPurchaseSourced() {
        // 解放期間中のプロ購入は当然プロ。購入が恒久的な付与なので
        // 由来は purchase（解放終了後も切れ目なくプロが続く）。
        let state = EntitlementService.evaluate(
            purchased: purchased(.pro, expiresInDays: 365),
            firstLaunchDate: t0, now: t0.addingTimeInterval(5 * day))
        XCTAssertEqual(state.plan, .pro)
        XCTAssertEqual(state.source, .purchase)
        XCTAssertEqual(state.purchaseExpiresAt, t0.addingTimeInterval(365 * day))
    }

    func testEvaluateKeepsPurchaseAfterIntroEnds() {
        let state = EntitlementService.evaluate(
            purchased: purchased(.pro, expiresInDays: 300),
            firstLaunchDate: t0, now: t0.addingTimeInterval(60 * day))
        XCTAssertEqual(state.plan, .pro)
        XCTAssertEqual(state.source, .purchase)
    }

    // MARK: - 購入解決

    func testResolvePurchasedPicksHighestUnexpiredPlan() {
        let resolved = EntitlementService.resolvePurchased([
            purchased(.standard, expiresInDays: 100),
            purchased(.pro, expiresInDays: 200),
        ], now: t0)
        XCTAssertEqual(resolved?.productID, SubscriptionProductID.pro)
    }

    func testResolvePurchasedIgnoresExpired() {
        let resolved = EntitlementService.resolvePurchased([
            purchased(.pro, expiresInDays: -1),
            purchased(.standard, expiresInDays: 100),
        ], now: t0)
        XCTAssertEqual(resolved?.productID, SubscriptionProductID.standard)

        let none = EntitlementService.resolvePurchased([
            purchased(.pro, expiresInDays: -1),
        ], now: t0)
        XCTAssertNil(none)
    }

    func testResolvePurchasedTreatsMissingExpirationAsValid() {
        let resolved = EntitlementService.resolvePurchased([
            purchased(.standard, expiresInDays: nil),
        ], now: t0)
        XCTAssertEqual(resolved?.productID, SubscriptionProductID.standard)
    }

    func testResolvePurchasedIgnoresUnknownProducts() {
        let resolved = EntitlementService.resolvePurchased([
            PurchasedSubscription(productID: "com.example.other", expirationDate: nil),
        ], now: t0)
        XCTAssertNil(resolved)
    }

    func testProductIDMapping() {
        XCTAssertEqual(SubscriptionProductID.plan(for: SubscriptionProductID.standard), .standard)
        XCTAssertEqual(SubscriptionProductID.plan(for: SubscriptionProductID.pro), .pro)
        XCTAssertNil(SubscriptionProductID.plan(for: "com.kakihara1124.fishcounterwatch.pro.monthly"))
    }

    // MARK: - プラン変更の種別判定

    func testPlanChangeKindNewPurchaseWhenNothingPurchased() {
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: nil, to: .standard), .newPurchase)
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: nil, to: .pro), .newPurchase)
    }

    func testPlanChangeKindNewPurchaseFromFree() {
        // フリーは「購入済みプランなし」と同義なので新規購入。
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: .free, to: .standard), .newPurchase)
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: .free, to: .pro), .newPurchase)
    }

    func testPlanChangeKindUpgrade() {
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: .standard, to: .pro), .upgrade)
    }

    func testPlanChangeKindDowngrade() {
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: .pro, to: .standard), .downgrade)
    }

    func testPlanChangeKindSamePlan() {
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: .standard, to: .standard), .samePlan)
        XCTAssertEqual(
            EntitlementService.planChangeKind(from: .pro, to: .pro), .samePlan)
    }

    // MARK: - 購入成功時の案内文

    func testPurchaseNoticeNewPurchase() {
        XCTAssertEqual(
            EntitlementService.purchaseNotice(kind: .newPurchase, targetPlan: .standard),
            "スタンダードを開始しました")
        XCTAssertEqual(
            EntitlementService.purchaseNotice(kind: .newPurchase, targetPlan: .pro),
            "プロを開始しました")
    }

    func testPurchaseNoticeUpgrade() {
        XCTAssertEqual(
            EntitlementService.purchaseNotice(kind: .upgrade, targetPlan: .pro),
            "プロに変更しました。すぐに切り替わります。旧プランの未経過分は日割りで調整されます。")
    }

    func testPurchaseNoticeDowngrade() {
        XCTAssertEqual(
            EntitlementService.purchaseNotice(kind: .downgrade, targetPlan: .standard),
            "次回更新日からスタンダードに切り替わります。それまでは現在のプランのまま使えます")
    }

    func testPurchaseNoticeSamePlan() {
        XCTAssertEqual(
            EntitlementService.purchaseNotice(kind: .samePlan, targetPlan: .pro),
            "すでにプロをご利用中です")
    }

    func testPurchaseNoticeNewPurchaseStandardDuringIntroUnlock() {
        // 初月解放中にスタンダードを買った場合、有効プランは解放終了まで
        // プロのままである旨を補足する。
        let notice = EntitlementService.purchaseNotice(
            kind: .newPurchase, targetPlan: .standard, duringIntroUnlock: true)
        XCTAssertTrue(notice.hasPrefix("スタンダードを開始しました"))
        XCTAssertTrue(notice.contains("初月解放期間が終わるまでプロが続き"))
    }

    func testPurchaseNoticeNewPurchaseProDuringIntroUnlockHasNoStandardNote() {
        // 解放中にプロを買った場合は購入由来でプロがそのまま続くため補足なし。
        XCTAssertEqual(
            EntitlementService.purchaseNotice(
                kind: .newPurchase, targetPlan: .pro, duringIntroUnlock: true),
            "プロを開始しました")
    }

    // MARK: - EntitlementState の配信往復

    func testEntitlementStateRoundTrip() throws {
        let state = EntitlementState(
            plan: .pro, source: .introUnlock,
            introEndsAt: t0.addingTimeInterval(30 * day))
        let data = try XCTUnwrap(state.encodedData())
        XCTAssertEqual(EntitlementState.decoded(from: data), state)
    }

    func testEntitlementStateDecodedReturnsNilForGarbage() {
        XCTAssertNil(EntitlementState.decoded(from: Data("not json".utf8)))
        XCTAssertNil(EntitlementState.decoded(from: Data()))
    }

    // MARK: - FirstLaunchStore

    private final class FakeDateStore: KeyValueDateStoring {
        var values: [String: Date] = [:]
        func date(forKey key: String) -> Date? { values[key] }
        func setDate(_ date: Date?, forKey key: String) { values[key] = date }
    }

    func testFirstLaunchRecordsNowWhenNothingStored() {
        let local = FakeDateStore()
        let cloud = FakeDateStore()
        let store = FirstLaunchStore(local: local, cloud: cloud)
        let resolved = store.resolveFirstLaunchDate(now: t0)
        XCTAssertEqual(resolved, t0)
        XCTAssertEqual(local.values[FirstLaunchStore.key], t0)
        XCTAssertEqual(cloud.values[FirstLaunchStore.key], t0, "iCloud 側にも控えを残す")
    }

    func testFirstLaunchRestoresFromCloudAfterReinstall() {
        // 再インストールでローカルが消えても、iCloud の控えから復元し、
        // ローカルへも書き戻す（初月リセットの抑止）。
        let local = FakeDateStore()
        let cloud = FakeDateStore()
        cloud.values[FirstLaunchStore.key] = t0
        let store = FirstLaunchStore(local: local, cloud: cloud)
        let resolved = store.resolveFirstLaunchDate(now: t0.addingTimeInterval(40 * day))
        XCTAssertEqual(resolved, t0)
        XCTAssertEqual(local.values[FirstLaunchStore.key], t0)
    }

    func testFirstLaunchUsesLocalWhenCloudMissing() {
        let local = FakeDateStore()
        local.values[FirstLaunchStore.key] = t0
        let cloud = FakeDateStore()
        let store = FirstLaunchStore(local: local, cloud: cloud)
        let resolved = store.resolveFirstLaunchDate(now: t0.addingTimeInterval(3 * day))
        XCTAssertEqual(resolved, t0)
        XCTAssertEqual(cloud.values[FirstLaunchStore.key], t0, "控えが無い側へ補う")
    }

    func testFirstLaunchEarliestDateWins() {
        // 両方にある場合は古い方を正とし、新しい側を書き戻す
        // （後から入れた側の日付で初月が伸びないように）。
        let local = FakeDateStore()
        local.values[FirstLaunchStore.key] = t0.addingTimeInterval(20 * day)
        let cloud = FakeDateStore()
        cloud.values[FirstLaunchStore.key] = t0
        let store = FirstLaunchStore(local: local, cloud: cloud)
        let resolved = store.resolveFirstLaunchDate(now: t0.addingTimeInterval(25 * day))
        XCTAssertEqual(resolved, t0)
        XCTAssertEqual(local.values[FirstLaunchStore.key], t0)
    }

    // MARK: - FirstLaunchStore: 読み取り専用の既存日取得（中-3 対応）

    func testExistingFirstLaunchDateIsNilWhenNothingStored() {
        let store = FirstLaunchStore(local: FakeDateStore(), cloud: FakeDateStore())
        XCTAssertNil(store.existingFirstLaunchDate())
    }

    func testExistingFirstLaunchDateReadsLocalAndCloud() {
        let localOnly = FakeDateStore()
        localOnly.values[FirstLaunchStore.key] = t0
        XCTAssertEqual(
            FirstLaunchStore(local: localOnly, cloud: FakeDateStore())
                .existingFirstLaunchDate(), t0)

        let cloudOnly = FakeDateStore()
        cloudOnly.values[FirstLaunchStore.key] = t0
        XCTAssertEqual(
            FirstLaunchStore(local: FakeDateStore(), cloud: cloudOnly)
                .existingFirstLaunchDate(), t0)
    }

    func testExistingFirstLaunchDateEarliestWins() {
        let local = FakeDateStore()
        local.values[FirstLaunchStore.key] = t0.addingTimeInterval(20 * day)
        let cloud = FakeDateStore()
        cloud.values[FirstLaunchStore.key] = t0
        XCTAssertEqual(
            FirstLaunchStore(local: local, cloud: cloud).existingFirstLaunchDate(),
            t0, "resolve と同じく古い方を正とする")
    }

    func testExistingFirstLaunchDateDoesNotWrite() {
        // 読み取り専用であること: 片側だけにあっても、もう片側へ
        // 控えを補完しない（resolveFirstLaunchDate との違い）。
        let local = FakeDateStore()
        local.values[FirstLaunchStore.key] = t0
        let cloud = FakeDateStore()
        let store = FirstLaunchStore(local: local, cloud: cloud)
        _ = store.existingFirstLaunchDate()
        XCTAssertNil(cloud.values[FirstLaunchStore.key], "書き込みはしない")
        XCTAssertEqual(local.values[FirstLaunchStore.key], t0)
    }

    func testFirstLaunchWorksWithoutCloud() {
        let local = FakeDateStore()
        let store = FirstLaunchStore(local: local, cloud: nil)
        XCTAssertEqual(store.resolveFirstLaunchDate(now: t0), t0)
        XCTAssertEqual(store.resolveFirstLaunchDate(now: t0.addingTimeInterval(day)), t0)
    }

    // MARK: - FeatureGate: 機能の可否

    func testKeepLimitAndNightModeRequireStandardOrAbove() {
        XCTAssertFalse(FeatureGate.canUseKeepLimit(plan: .free))
        XCTAssertTrue(FeatureGate.canUseKeepLimit(plan: .standard))
        XCTAssertTrue(FeatureGate.canUseKeepLimit(plan: .pro))
        XCTAssertFalse(FeatureGate.canUseNightMode(plan: .free))
        XCTAssertTrue(FeatureGate.canUseNightMode(plan: .standard))
        XCTAssertTrue(FeatureGate.canUseNightMode(plan: .pro))
    }

    func testAnalysisSizeAndCSVRequirePro() {
        for plan in [SubscriptionPlan.free, .standard] {
            XCTAssertFalse(FeatureGate.canUseAnalysis(plan: plan))
            XCTAssertFalse(FeatureGate.canRecordSize(plan: plan))
            XCTAssertFalse(FeatureGate.canExportCSV(plan: plan))
        }
        XCTAssertTrue(FeatureGate.canUseAnalysis(plan: .pro))
        XCTAssertTrue(FeatureGate.canRecordSize(plan: .pro))
        XCTAssertTrue(FeatureGate.canExportCSV(plan: .pro))
    }

    // MARK: - FeatureGate: 履歴の可視範囲

    func testFreeHistoryVisibleWithin30Days() {
        let now = t0.addingTimeInterval(100 * day)
        XCTAssertTrue(FeatureGate.isHistoryVisible(
            plan: .free, tripStartedAt: now.addingTimeInterval(-29 * day), now: now))
        XCTAssertTrue(FeatureGate.isHistoryVisible(
            plan: .free, tripStartedAt: now.addingTimeInterval(-30 * day), now: now),
            "ちょうど30日前は見られる側に倒す")
        XCTAssertFalse(FeatureGate.isHistoryVisible(
            plan: .free, tripStartedAt: now.addingTimeInterval(-30 * day - 1), now: now))
    }

    func testPaidHistoryIsUnlimited() {
        let now = t0.addingTimeInterval(400 * day)
        let old = t0
        XCTAssertTrue(FeatureGate.isHistoryVisible(plan: .standard, tripStartedAt: old, now: now))
        XCTAssertTrue(FeatureGate.isHistoryVisible(plan: .pro, tripStartedAt: old, now: now))
    }

    // MARK: - FeatureGate: 魚種の制限

    private func hit(speciesID: UUID, caughtAt: Date, deleted: Bool = false) -> Hit {
        let hit = Hit(tripID: UUID(), speciesID: speciesID, caughtAt: caughtAt)
        hit.isLogicallyDeleted = deleted
        return hit
    }

    func testFavoriteSpeciesIsEarliestValidHit() {
        let favorite = UUID()
        let other = UUID()
        let hits = [
            hit(speciesID: other, caughtAt: t0.addingTimeInterval(3600)),
            hit(speciesID: favorite, caughtAt: t0),
            hit(speciesID: UUID(), caughtAt: t0.addingTimeInterval(-3600), deleted: true),
        ]
        XCTAssertEqual(
            FeatureGate.favoriteSpeciesID(hits: hits, currentSpeciesID: other),
            favorite,
            "論理削除済みは除き、最も早い有効 Hit の魚種が本命")
    }

    func testFavoriteSpeciesFallsBackToCurrentWhenNoHits() {
        let current = UUID()
        XCTAssertEqual(FeatureGate.favoriteSpeciesID(hits: [], currentSpeciesID: current), current)
        XCTAssertNil(FeatureGate.favoriteSpeciesID(hits: [], currentSpeciesID: nil))
    }

    func testFreeCanUseOnlyFavoriteSpecies() {
        let favorite = UUID()
        let other = UUID()
        XCTAssertTrue(FeatureGate.isSpeciesUsable(plan: .free, speciesID: favorite, favoriteSpeciesID: favorite))
        XCTAssertFalse(FeatureGate.isSpeciesUsable(plan: .free, speciesID: other, favoriteSpeciesID: favorite))
        XCTAssertTrue(FeatureGate.isSpeciesUsable(plan: .standard, speciesID: other, favoriteSpeciesID: favorite))
        XCTAssertTrue(FeatureGate.isSpeciesUsable(plan: .pro, speciesID: other, favoriteSpeciesID: favorite))
    }

    func testFreeSpeciesUnrestrictedUntilFavoriteDecided() {
        let any = UUID()
        XCTAssertTrue(FeatureGate.isSpeciesUsable(plan: .free, speciesID: any, favoriteSpeciesID: nil),
                      "本命が未確定なら、選択そのものが本命の決定になるため制限しない")
    }

    func testUsableSpeciesIDs() {
        let favorite = UUID()
        let others = [UUID(), UUID()]
        let candidates = [favorite] + others
        XCTAssertEqual(
            FeatureGate.usableSpeciesIDs(plan: .free, candidateIDs: candidates, favoriteSpeciesID: favorite),
            [favorite])
        XCTAssertEqual(
            FeatureGate.usableSpeciesIDs(plan: .standard, candidateIDs: candidates, favoriteSpeciesID: favorite),
            Set(candidates))
    }
}

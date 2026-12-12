import Foundation
import FishingCore

/// iPhone 側の ViewModel。Watch の `WatchSessionModel` と同じ流儀で、
/// データの読み書きは全て FishingCore の `TripRepository` 経由に統一し、
/// 本クラスは「表示すべき状態」のキャッシュを持つ。
///
/// 同期で Watch 側の変更が届いた場合も含め、画面表示・復帰・各操作のたびに
/// `reload()` で読み直して表示と実データを一致させる。
/// 集計そのものは Domain 層（`CatchStats` / `TripAnalytics`）の純関数の責務で、
/// ここでは名前解決と並び替えだけを行う。
@MainActor
@Observable
final class PhoneModel {

    private let appModel: AppModel
    var repository: TripRepository { appModel.repository }
    var syncCoordinator: SyncCoordinator { appModel.syncCoordinator }
    var startupError: String? { appModel.startupError }

    /// 課金のサービス層。プラン判定はここが一元管理し、判定結果は
    /// Watch へも配信される（技術設計書 §5.3）。
    let subscriptions: SubscriptionManager

    /// 現在の有効プラン判定（画面の制限表示はこれと `FeatureGate` で決める）。
    var entitlement: EntitlementState { subscriptions.state }

    /// 全釣行（開始が新しい順。論理削除済みは含まない）。
    private(set) var trips: [Trip] = []
    /// 釣行 ID → その釣行の Hit（論理削除済みを含む。集計は Domain 層が有効分だけ数える）。
    private(set) var hitsByTrip: [UUID: [Hit]] = [:]
    /// 選択候補に出せる魚種（論理削除済みを除く）。
    private(set) var candidates: [Species] = []
    /// 魚種 ID → 表示名（削除済み魚種の名前も解決する）。
    private(set) var speciesNames: [UUID: String] = [:]
    /// 場所マスタ（論理削除済みを除く）。
    private(set) var places: [Place] = []
    /// 場所 ID → 表示名（削除済み場所の名前も解決する）。
    private(set) var placeNames: [UUID: String] = [:]
    /// フィールドマスタ（論理削除済みを除く、登録順＝sortOrder 昇順）。
    private(set) var fields: [Field] = []
    /// フィールド ID → 表示名（削除済みフィールドの名前も解決する）。
    private(set) var fieldNames: [UUID: String] = [:]
    /// 魚種 ID → 累計ヒット数（頻度順ソート・設定画面の表示用）。
    private(set) var cumulativeCounts: [UUID: Int] = [:]
    /// 釣行 ID → 現在の魚種（進行中ミラー表示用）。
    private(set) var currentSpeciesByTrip: [UUID: UUID] = [:]

    init(appModel: AppModel) {
        self.appModel = appModel
        self.subscriptions = SubscriptionManager(appModel: appModel)
        // 同期受信の適用完了通知で一覧を読み直す（重大-1 対応: Watch 側の
        // 変更が届いたときに iPhone の表示も同じ通知経路で一致させる）。
        appModel.syncCoordinator.onDidApplyRemoteChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.reload()
                // §4.3 取得タイミング1: 釣行開始イベントの同期受信も
                // この経路で届くため、当日＋翌日分の潮データを先読みする。
                self?.prefetchTidesIfNeeded()
            }
        }
        subscriptions.start()
        reload()
    }

    // MARK: - 潮データの先読み（§4.3）

    /// 先読みの多重起動ガード（起動・復帰・同期受信が重なっても1本だけ走らせる）。
    private var tidePrefetchInFlight = false

    /// 当日＋翌日分の潮データを最寄り地点について先行取得する
    /// （§4.3 取得タイミング1・2）。
    ///
    /// 地点の決定は履歴詳細のカルテと同じ順序（§4.2）:
    /// 直近の釣行のスナップショット地点 → 直近の釣行の GPS 最寄り → 前回使用。
    /// 地点が決まらない・取得に失敗しても通常操作には一切影響しない
    /// （失敗は TideService 側で握り潰される）。
    /// アプリ起動／フォアグラウンド復帰時は ContentView から呼ばれる。
    func prefetchTidesIfNeeded() {
        guard !tidePrefetchInFlight, let stationID = prefetchStationID() else { return }
        tidePrefetchInFlight = true
        Task { [weak self] in
            await TideService.prefetchTodayAndTomorrow(stationID: stationID)
            await MainActor.run { self?.tidePrefetchInFlight = false }
        }
    }

    private func prefetchStationID() -> String? {
        // trips は開始が新しい順。
        for trip in trips {
            if let stationID = trip.tideSnapshot?.stationID {
                return stationID
            }
        }
        for trip in trips {
            if let latitude = trip.latitude, let longitude = trip.longitude,
               let station = TideStations.nearest(latitude: latitude, longitude: longitude) {
                return station.id
            }
        }
        return UserDefaults.standard.string(forKey: TideService.lastStationDefaultsKey)
    }

    // MARK: - 読み込み

    func reload() {
        // 時間経過によるプラン変化（初月解放の終了など）もここで取り込む。
        subscriptions.reevaluate()
        let repo = repository
        let allTrips = (try? repo.allTrips()) ?? []
        trips = allTrips
        // 夜間モード「自動」の日没連動用: 同期で届いた直近の釣行開始座標を
        // 「最後に判明している座標」として保持する（Watch 側は開始フローで記録）。
        if let latest = allTrips.first(where: { $0.latitude != nil && $0.longitude != nil }),
           let latitude = latest.latitude, let longitude = latest.longitude {
            NightMode.recordLastKnownCoordinate(
                GeoCoordinate(latitude: latitude, longitude: longitude)
            )
        }

        var hitsMap: [UUID: [Hit]] = [:]
        var currentMap: [UUID: UUID] = [:]
        for trip in allTrips {
            hitsMap[trip.id] = (try? repo.hits(tripID: trip.id)) ?? []
            if let current = try? repo.currentSpeciesID(forTrip: trip.id) {
                currentMap[trip.id] = current
            }
        }
        hitsByTrip = hitsMap
        currentSpeciesByTrip = currentMap
        candidates = (try? repo.speciesCandidates()) ?? []
        places = (try? repo.places()) ?? []
        fields = (try? repo.fields()) ?? []

        let validHits = (try? repo.allValidHits()) ?? []
        cumulativeCounts = CatchStats.countBySpecies(validHits)
        rebuildNameCaches(validHits: validHits)
    }

    private func rebuildNameCaches(validHits: [Hit]) {
        let repo = repository
        var names: [UUID: String] = [:]
        for species in candidates {
            names[species.id] = species.name
        }
        // 候補に無い（削除済み）魚種の名前も、履歴表示のために解決する。
        var unknownIDs = Set<UUID>()
        for hit in validHits where names[hit.speciesID] == nil {
            unknownIDs.insert(hit.speciesID)
        }
        for trip in trips {
            if let current = trip.currentSpeciesID, names[current] == nil {
                unknownIDs.insert(current)
            }
        }
        for id in unknownIDs {
            if let resolved = try? repo.speciesName(id: id) {
                names[id] = resolved
            }
        }
        speciesNames = names

        var placeNameMap: [UUID: String] = [:]
        for place in places {
            placeNameMap[place.id] = place.name
        }
        for trip in trips {
            if let placeID = trip.placeID, placeNameMap[placeID] == nil,
               let resolved = try? repo.place(id: placeID) {
                placeNameMap[placeID] = resolved.name
            }
        }
        placeNames = placeNameMap

        var fieldNameMap: [UUID: String] = [:]
        for field in fields {
            fieldNameMap[field.id] = field.name
        }
        // 候補に無い（削除済み）フィールドの名前も、履歴表示のために解決する。
        for trip in trips {
            if let fieldID = trip.fieldID, fieldNameMap[fieldID] == nil,
               let resolved = try? repo.field(id: fieldID) {
                fieldNameMap[fieldID] = resolved.name
            }
        }
        fieldNames = fieldNameMap
    }

    // MARK: - 派生値

    /// 進行中の釣行（正常系では最大1件）。
    var activeTrip: Trip? {
        trips.first { $0.state == .active }
    }

    /// 終了済みの釣行（履歴・分析の対象）。
    var finishedTrips: [Trip] {
        trips.filter { $0.state == .finished }
    }

    func trip(id: UUID) -> Trip? {
        trips.first { $0.id == id }
    }

    func hits(for tripID: UUID) -> [Hit] {
        hitsByTrip[tripID] ?? []
    }

    func validHits(for tripID: UUID) -> [Hit] {
        CatchStats.validHits(hits(for: tripID))
    }

    func totalCount(for trip: Trip) -> Int {
        CatchStats.totalCount(hits(for: trip.id))
    }

    func keptCount(for trip: Trip) -> Int {
        CatchStats.keptCount(hits(for: trip.id))
    }

    func releasedCount(for trip: Trip) -> Int {
        CatchStats.releasedCount(hits(for: trip.id))
    }

    /// 魚種別の内訳（数の多い順、同数は名前順）。
    func breakdown(for trip: Trip) -> [(speciesID: UUID, name: String, count: Int, keptCount: Int)] {
        TripAnalytics.speciesBreakdown(hits: hits(for: trip.id))
            .map { (speciesID: $0.speciesID, name: name(for: $0.speciesID), count: $0.count, keptCount: $0.keptCount) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// その釣行で一番釣れた魚種の名前。ヒットがなければ nil。
    func topSpeciesName(for trip: Trip) -> String? {
        breakdown(for: trip).first?.name
    }

    /// 魚種 ID から表示名を引く（削除済みでも解決できる）。
    func name(for speciesID: UUID?) -> String {
        guard let speciesID else { return "—" }
        if let cached = speciesNames[speciesID] { return cached }
        return (try? repository.speciesName(id: speciesID)) ?? "不明"
    }

    /// 釣行に付いた場所名。未設定は nil。
    func placeName(for trip: Trip) -> String? {
        guard let placeID = trip.placeID else { return nil }
        return placeNames[placeID]
    }

    /// 釣行に付いたフィールド名。未設定は nil。
    func fieldName(for trip: Trip) -> String? {
        guard let fieldID = trip.fieldID else { return nil }
        return fieldNames[fieldID]
    }

    /// 行表示用の魚種サマリ（匹数順に最大3種までを「、」でつなぎ、
    /// 4種以上ある場合は末尾に「 ほか」を付ける）。ヒットがなければ nil。
    func speciesSummary(for trip: Trip) -> String? {
        let rows = breakdown(for: trip)
        guard !rows.isEmpty else { return nil }
        var text = rows.prefix(3).map(\.name).joined(separator: "、")
        if rows.count > 3 {
            text += " ほか"
        }
        return text
    }

    /// 並び替えた候補魚種（設定の並び順モードに従う）。
    func orderedCandidates(mode: SpeciesSortMode) -> [Species] {
        SpeciesOrdering.sorted(candidates, counts: cumulativeCounts, mode: mode)
    }

    /// その釣行の履歴がプランでロックされるか（フリーの30日制限）。
    /// ロックは表示だけの話で、データは消えない（再加入で復活する）。
    func isTripLocked(_ trip: Trip) -> Bool {
        !FeatureGate.isHistoryVisible(
            plan: entitlement.plan, tripStartedAt: trip.startedAt, now: Date())
    }

    /// 上限の状態（進行中ミラー・詳細の進捗表示用）。
    func limitStatus(for trip: Trip) -> KeepLimitStatus {
        KeepLimit.status(keptCount: keptCount(for: trip), limit: trip.keepLimit)
    }

    /// 上限の進捗（0...1）。上限なしは 0。
    func limitProgress(for trip: Trip) -> Double {
        guard let limit = trip.keepLimit, limit > 0 else { return 0 }
        return min(1, Double(keptCount(for: trip)) / Double(limit))
    }

    // MARK: - 釣行・ヒットの操作（操作後は reload して表示を一致させる）

    func finishTrip(_ tripID: UUID) {
        _ = try? repository.finishTrip(tripID: tripID)
        reload()
    }

    func deleteTrip(_ tripID: UUID) {
        _ = try? repository.deleteTrip(tripID: tripID)
        reload()
    }

    func updateKind(tripID: UUID, kind: TripKind) {
        _ = try? repository.updateTripKind(tripID: tripID, kind: kind)
        reload()
    }

    func updateMemo(tripID: UUID, memo: String) {
        _ = try? repository.updateTripMemo(tripID: tripID, memo: memo)
        reload()
    }

    func assignPlace(tripID: UUID, placeID: UUID?) {
        _ = try? repository.assignPlace(placeID: placeID, toTrip: tripID)
        reload()
    }

    func assignField(tripID: UUID, fieldID: UUID?) {
        _ = try? repository.setTripField(tripID: tripID, fieldID: fieldID)
        reload()
    }

    /// 場所名で find-or-create して、そのまま釣行へ割り当てる（後付けフロー。M7b）。
    /// 同名の場所が既にあれば再利用し、無ければ新規作成する（項目28:
    /// 場所は一覧から選ばず、名前の直接入力に一本化）。
    /// 座標は釣行の開始時座標を代表点として引き継ぐ（新規作成時のみ使われる）。
    func createPlaceAndAssign(tripID: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let trip = trip(id: tripID) else { return }
        do {
            let place = try repository.findOrCreatePlace(
                name: trimmed,
                latitude: trip.latitude,
                longitude: trip.longitude
            )
            _ = try repository.assignPlace(placeID: place.id, toTrip: tripID)
        } catch {
            // 作成できなければ割り当ては変えない。
        }
        reload()
    }

    func addManualHit(tripID: UUID, speciesID: UUID, caughtAt: Date, isKept: Bool) {
        _ = try? repository.addHit(
            tripID: tripID, speciesID: speciesID, caughtAt: caughtAt,
            isKept: isKept, origin: .manual
        )
        reload()
    }

    func deleteHit(_ hitID: UUID) {
        _ = try? repository.deleteHit(hitID: hitID)
        reload()
    }

    func setHitSpecies(_ hitID: UUID, speciesID: UUID) {
        _ = try? repository.setHitSpecies(hitID: hitID, speciesID: speciesID)
        reload()
    }

    func setHitKept(_ hitID: UUID, isKept: Bool) {
        _ = try? repository.setHitKept(hitID: hitID, isKept: isKept)
        reload()
    }

    func setHitSize(_ hitID: UUID, sizeCm: Double?) {
        _ = try? repository.setHitSize(hitID: hitID, sizeCm: sizeCm)
        reload()
    }

    /// ゼロ釣行を含む手動記録を作る。
    ///
    /// 開始→（場所の後付け）→（匹数分のヒットを手動追加）→終了、を
    /// リポジトリの通常経路で通すことで、同期・集計の扱いを通常の釣行と揃える。
    /// ヒットの時刻は開始時刻に寄せる（まとめて記録した事実の範囲）。
    func recordManualTrip(
        kind: TripKind,
        startedAt: Date,
        endedAt: Date,
        newPlaceName: String?,
        speciesID: UUID?,
        count: Int
    ) {
        do {
            let trip = try repository.startTrip(kind: kind, startedAt: startedAt)
            var targetPlaceID: UUID?
            if let newPlaceName {
                let trimmed = newPlaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let place = try repository.findOrCreatePlace(name: trimmed)
                    targetPlaceID = place.id
                }
            }
            if let targetPlaceID {
                _ = try repository.assignPlace(placeID: targetPlaceID, toTrip: trip.id)
            }
            if count > 0, let speciesID {
                for _ in 0..<count {
                    _ = try repository.addHit(
                        tripID: trip.id, speciesID: speciesID,
                        caughtAt: startedAt, origin: .manual
                    )
                }
            }
            _ = try repository.finishTrip(tripID: trip.id, endedAt: max(endedAt, startedAt))
        } catch {
            // 記録できなかった場合は一覧を読み直すだけにする。
        }
        reload()
    }

    // MARK: - 書き出し（CSV は Pro のみ・JSON は全プラン。ゲートは実行側でも守る）

    /// 全データ書き出し（JSON）。全プラン可。座標は FishingCore 側で
    /// 型レベルで含めない設計（`DataExport` 参照）。
    func exportJSONData() -> Data? {
        let allTrips = (try? repository.allTrips()) ?? []
        let validHits = (try? repository.allValidHits()) ?? []
        // 削除済みでも Hit が参照する魚種・場所は、復元時に名前を引けるよう含める。
        var speciesByID: [UUID: Species] = [:]
        for species in candidates { speciesByID[species.id] = species }
        var referencedSpecies = Set(validHits.map(\.speciesID))
        for trip in allTrips {
            if let current = trip.currentSpeciesID { referencedSpecies.insert(current) }
        }
        for id in referencedSpecies where speciesByID[id] == nil {
            if let resolved = try? repository.speciesIncludingDeleted(id: id) {
                speciesByID[id] = resolved
            }
        }
        var placeByID: [UUID: Place] = [:]
        for place in places { placeByID[place.id] = place }
        for trip in allTrips {
            if let placeID = trip.placeID, placeByID[placeID] == nil,
               let resolved = try? repository.place(id: placeID) {
                placeByID[placeID] = resolved
            }
        }
        // フィールドも魚種・場所と同じ方針: 候補に加え、釣行が参照する
        // 削除済みフィールドも名前解決できるよう含める。
        var fieldByID: [UUID: Field] = [:]
        for field in fields { fieldByID[field.id] = field }
        for trip in allTrips {
            if let fieldID = trip.fieldID, fieldByID[fieldID] == nil,
               let resolved = try? repository.field(id: fieldID) {
                fieldByID[fieldID] = resolved
            }
        }
        return try? DataExport.jsonData(
            trips: allTrips,
            hits: validHits,
            species: Array(speciesByID.values),
            places: Array(placeByID.values),
            fields: Array(fieldByID.values)
        )
    }

    /// CSV 書き出し。**Pro のみ**。UI 表示だけでなく、ここでも
    /// `FeatureGate` を確認してから生成する（見た目だけ隠す形にしない）。
    func exportCSVString() -> String? {
        guard FeatureGate.canExportCSV(plan: entitlement.plan) else { return nil }
        return DataExport.csv(
            trips: (try? repository.allTrips()) ?? [],
            hits: (try? repository.allValidHits()) ?? [],
            speciesName: { [speciesNames] id in speciesNames[id] },
            placeName: { [placeNames] id in placeNames[id] },
            fieldName: { [fieldNames] id in fieldNames[id] }
        )
    }

    // MARK: - 潮汐スナップショット

    /// 取得できた潮汐を Trip に後追いで保存する（§4.3。カルテ表示の使い回しと
    /// 分析側の参照のため）。失敗しても表示側は TideDay を直接使うため、
    /// ここでは握り潰して再読込だけ行う。
    func saveTideSnapshot(tripID: UUID, snapshot: TideSnapshot) {
        _ = try? repository.updateTripTideSnapshot(tripID: tripID, snapshot: snapshot)
        reload()
    }

    // MARK: - 全データ削除

    /// 全データ削除の結果（設定画面の完了表示が実結果に基づいて出すため、
    /// 削除の成否を呼び出し側へ返す。レビュー 中-4 対応）。
    struct DeleteAllOutcome {
        /// 削除結果。nil は削除自体が失敗したことを表す。
        var result: TripRepository.DeleteAllDataResult?
    }

    /// 全データ削除（設定の2段階確認の先で呼ばれる）。
    ///
    /// リポジトリの一括削除（論理削除＋削除スナップショットの同期発火）だけを
    /// 行う。かつては削除後に魚種プリセットを再投入していたが、初期プリセット
    /// 自体を廃止した（2026-12-11 実機フィードバック項目7）ため、削除後は
    /// 魚種マスタも空に戻る。初回起動日・課金状態には一切触れない。
    /// 失敗を握り潰さず、結果は `DeleteAllOutcome` で呼び出し側へ返す。
    @discardableResult
    func deleteAllData() -> DeleteAllOutcome {
        let result = try? repository.deleteAllUserData()
        reload()
        return DeleteAllOutcome(result: result)
    }

    // MARK: - 魚種マスタ

    func addSpecies(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = try? repository.addSpecies(name: trimmed)
        reload()
    }

    /// 改名。同名の別魚種がある場合はリポジトリが拒否する（false を返す）。
    @discardableResult
    func renameSpecies(id: UUID, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let result = try? repository.renameSpecies(id: id, to: trimmed)
        reload()
        return result != nil
    }

    func deleteSpecies(id: UUID) {
        _ = try? repository.deleteSpecies(id: id)
        reload()
    }

    // MARK: - フィールドマスタ

    func addField(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = try? repository.addField(name: trimmed)
        reload()
    }

    /// 改名。同名の別フィールドがある場合はリポジトリが拒否する（false を返す）。
    @discardableResult
    func renameField(id: UUID, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let result = try? repository.renameField(id: id, to: trimmed)
        reload()
        return result != nil
    }

    func deleteField(id: UUID) {
        _ = try? repository.deleteField(id: id)
        reload()
    }
}

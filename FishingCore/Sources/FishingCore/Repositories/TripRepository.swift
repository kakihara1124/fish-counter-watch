import Foundation
import SwiftData

/// SwiftData への読み書きを担うリポジトリ層（技術設計書 §1.4 / §2 / §3.2）。
///
/// 責務:
/// - 釣行の開始・+1・リリース切替・Undo・終了（いずれも **操作のたびに即時 save** し、
///   クラッシュ・バッテリー切れでも最後のヒットまで復元できるようにする。§1.4）
/// - 起動時の「進行中 Trip」の取得（復元 API）
/// - 魚種マスタの CRUD と地域プリセットの投入（重複チェックはアプリ層で担保。§2.7）
/// - 場所の後付け（M7b）
///
/// 同期との接続:
/// - 変更のたびに、変更後レコードのスナップショット（`SyncPayload`）を
///   `onRecordChange` へ渡す。イベント化（deviceID 付与・送信・ack 管理）は
///   `SyncCoordinator` の責務であり、本クラスは WatchConnectivity を知らない。
/// - 本クラスを使わない経路（同期受信のマージ等）で変わった内容はここでは発火しない。
///
/// スレッドについて: 保持する `ModelContext` と同一の実行コンテキスト
/// （アプリのメインコンテキストを想定）からのみ呼ぶこと。
public final class TripRepository {

    /// このリポジトリが操作するコンテキスト。同期マージ（`RecordMerger`）も
    /// 同じコンテキストに対して行う前提のため、`SyncCoordinator` から参照できるよう公開する。
    public let context: ModelContext

    /// レコード変更時の通知（変更後スナップショット）。同期層が購読する。
    public var onRecordChange: ((SyncPayload) -> Void)?

    public init(context: ModelContext) {
        self.context = context
    }

    /// コンテナから専用コンテキストを作る便利イニシャライザ。
    public convenience init(container: ModelContainer) {
        self.init(context: ModelContext(container))
    }

    // MARK: - 釣行（Trip）

    /// 釣行を開始する。即時 save し、Trip のスナップショットを同期層へ渡す。
    /// `currentSpeciesID` は本命魚種（開始時点で選択中の魚種）。永続化されるため、
    /// 初ヒット前に再起動しても選択が復元される（レビュー 1-1）。
    @discardableResult
    public func startTrip(
        kind: TripKind = .boat,
        keepLimit: Int? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        timeZoneID: String = TimeZone.current.identifier,
        startedAt: Date = Date(),
        currentSpeciesID: UUID? = nil,
        fieldID: UUID? = nil
    ) throws -> Trip {
        let trip = Trip(
            startedAt: startedAt,
            timeZoneID: timeZoneID,
            kind: kind,
            keepLimit: keepLimit,
            latitude: latitude,
            longitude: longitude,
            currentSpeciesID: currentSpeciesID,
            fieldID: fieldID
        )
        context.insert(trip)
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 進行中の Trip を返す（起動時の復元 API。§1.4）。
    ///
    /// 正常系では最大1件。万一複数あれば開始が最も新しいものを返す
    /// （残りは不整合データとして呼び出し側で終了扱いにする等の判断を委ねる）。
    public func activeTrip() throws -> Trip? {
        // #Predicate 内の enum 比較は不可（マクロ展開でコンパイルエラー、
        // 定数に捕捉しても実行時に unsupportedPredicate になる）ため、
        // Predicate は Bool 条件だけにし、state はメモリ上で絞り込む。
        // 対象は未削除の Trip のみで件数も少ないため実用上の問題はない。
        let descriptor = FetchDescriptor<Trip>(
            predicate: #Predicate { !$0.isLogicallyDeleted },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
        )
        return try context.fetch(descriptor).first { $0.state == .active }
    }

    /// 全 Trip（履歴表示用）。論理削除済みは既定で除く。
    public func allTrips(includeDeleted: Bool = false) throws -> [Trip] {
        let descriptor = FetchDescriptor<Trip>(
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
        )
        let trips = try context.fetch(descriptor)
        return includeDeleted ? trips : trips.filter { !$0.isLogicallyDeleted }
    }

    public func trip(id: UUID) throws -> Trip? {
        try fetchTrip(id: id)
    }

    /// 釣行を終了する（state = finished、endedAt を記録）。即時 save。
    ///
    /// 冪等（レビュー 1-4）: 既に終了済みの Trip に対して再度呼んでも no-op とし、
    /// `endedAt` / `updatedAt` を上書きしない（UI の二重タップや復元フローの
    /// 重なりで釣行時間が静かに延びるのを防ぐ）。その場合は既存の Trip を
    /// そのまま返し、同期ペイロードも発火しない。
    @discardableResult
    public func finishTrip(tripID: UUID, endedAt: Date = Date()) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        if trip.state == .finished {
            return trip
        }
        trip.state = .finished
        trip.endedAt = endedAt
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 釣行を論理削除する（履歴からの削除。物理削除は v1 では行わない。§2.1）。
    ///
    /// 配下の Hit の扱い（レビュー 1-3 で責務を明記）:
    /// 本メソッドは配下 Hit を一括論理削除**しない**。Hit は独立レコードとして
    /// 残り、同期の収束（削除は Trip のスナップショットだけで伝播する）を
    /// 単純に保つ。その代わり、**全釣行横断の集計・分析・全データ書き出しは
    /// 必ず `allValidHits()` を経由し、削除済み Trip の Hit を除外する**こと。
    /// これは本リポジトリの責務としてここに明記する（`hits(tripID:)` は
    /// 釣行単位の取得であり、削除済み Trip に対して使うのは呼び出し側の判断）。
    @discardableResult
    public func deleteTrip(tripID: UUID) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.isLogicallyDeleted = true
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 全データ削除の結果（UI が件数表示に使う）。
    public struct DeleteAllDataResult: Equatable, Sendable {
        public var tripCount: Int
        public var hitCount: Int
        public var placeCount: Int
        public var speciesCount: Int
        public var fieldCount: Int
    }

    /// 全データ削除（設定の「全データを削除」。要件の最終チェック決定）。
    ///
    /// 対象は利用者データの全て: Trip / Hit / Place / Species / Field を論理削除し、
    /// **各レコードの削除スナップショットを同期層へ発火する**（Watch へも
    /// 既存の論理削除＋同期の仕組みで伝播し、Watch 側でも進行中釣行は
    /// 復元されなくなる）。物理削除はしない（§2.1 の規約どおり）。
    ///
    /// 魚種マスタの判断: カスタム魚種だけでなくプリセット魚種も含め全て
    /// 論理削除する（「全データ」の意味を優先）。プリセットは利用者データ
    /// ではなく初期投入データなので、削除後に候補が空で詰まらないよう、
    /// **アプリ層が削除直後にプリセットを再投入する**（本 API 自体は削除のみ）。
    /// 再投入されるプリセットは新規 ID を持ち、過去 Hit は削除済みのため
    /// 参照がぶら下がることはない。
    ///
    /// 消さないもの（課金・初回起動の保全）:
    /// - 初回起動日（FirstLaunchStore / UserDefaults / iCloud KVS）には触れない
    /// - StoreKit の購買状態・配信済み Entitlement には触れない
    /// - 設定の表示系プリファレンス（UserDefaults）も本 API の対象外
    ///   （データ削除と設定リセットは別の操作として分ける判断）
    @discardableResult
    public func deleteAllUserData() throws -> DeleteAllDataResult {
        let now = Date()
        let trips = try context.fetch(FetchDescriptor<Trip>())
            .filter { !$0.isLogicallyDeleted }
        let hits = try context.fetch(FetchDescriptor<Hit>())
            .filter { !$0.isLogicallyDeleted }
        let places = try context.fetch(FetchDescriptor<Place>())
            .filter { !$0.isLogicallyDeleted }
        let species = try context.fetch(FetchDescriptor<Species>())
            .filter { !$0.isLogicallyDeleted }
        let fields = try context.fetch(FetchDescriptor<Field>())
            .filter { !$0.isLogicallyDeleted }

        for trip in trips { trip.isLogicallyDeleted = true; trip.updatedAt = now }
        for hit in hits { hit.isLogicallyDeleted = true; hit.updatedAt = now }
        for place in places { place.isLogicallyDeleted = true; place.updatedAt = now }
        for item in species { item.isLogicallyDeleted = true; item.updatedAt = now }
        for field in fields { field.isLogicallyDeleted = true; field.updatedAt = now }
        try context.save()

        // 削除世代を先に発火する（重大-2 対応）。世代を受けた相手は、
        // 世代より前に始まった釣行・世代以前のヒットの非削除
        // スナップショットを「削除後の継続操作」として抑止し、消した
        // データが LWW で復活しない。設計は `DeletionEpoch.swift` 参照。
        emit(.deletionEpoch(DeletionEpochDTO(deletedAt: now)))

        // 削除の伝播はスナップショットの発火が前提。save 後に全件を発火する。
        for trip in trips { emit(.trip(TripDTO(trip))) }
        for hit in hits { emit(.hit(HitDTO(hit))) }
        for place in places { emit(.place(PlaceDTO(place))) }
        for item in species { emit(.species(SpeciesDTO(item))) }
        for field in fields { emit(.field(FieldDTO(field))) }

        return DeleteAllDataResult(
            tripCount: trips.count,
            hitCount: hits.count,
            placeCount: places.count,
            speciesCount: species.count,
            fieldCount: fields.count
        )
    }

    /// 全釣行横断の有効な Hit 一覧（集計・分析・全データ書き出し用）。
    ///
    /// 論理削除済みの Hit に加え、**削除済み Trip に属する Hit と、
    /// 対応する Trip が存在しない Hit を除外する**（レビュー 1-3 の担保）。
    /// 横断集計・書き出しはこのヘルパーを経由すること。
    public func allValidHits() throws -> [Hit] {
        let validTripIDs = Set(try allTrips().map(\.id))
        let descriptor = FetchDescriptor<Hit>(
            sortBy: [SortDescriptor(\.caughtAt, order: .forward)]
        )
        return try context.fetch(descriptor).filter {
            !$0.isLogicallyDeleted && validTripIDs.contains($0.tripID)
        }
    }

    // MARK: - ヒット（Hit）

    /// +1（ヒット追加）。**追加と同時に save する**（即時永続化。§1.4）。
    ///
    /// `speciesID` は「いま選択中の魚種」を呼び出し側が渡す。+1 した魚種が
    /// そのまま現在魚種になるため、Trip の `currentSpeciesID` も合わせて
    /// 更新する（変わった場合のみ Trip のスナップショットも同期発火する）。
    ///
    /// 状態検証（レビュー 1-5）: 次の場合は `RepositoryError` を投げて拒否する。
    /// - Trip が存在しない（`tripNotFound`。孤児 Hit を作らない）
    /// - Trip が論理削除済み（`tripDeleted`）
    /// - origin が .watch / .phone で Trip が進行中でない（`tripNotActive`）。
    ///   終了済み Trip への追加は事後修正（origin.manual）のみ許可する（§3.5 の前提）
    /// `coordinate` は +1 の瞬間に付ける GPS 座標（任意・既定 nil）。
    /// 呼び出し側が `HitCoordinateCapture` の判定を通った座標だけを渡す
    /// 前提で、本メソッドは検証せずそのまま記録する。既存の呼び出し元
    /// （手動記録など）は引数を省略すれば座標なしで従来どおり動く。
    @discardableResult
    public func addHit(
        tripID: UUID,
        speciesID: UUID,
        caughtAt: Date = Date(),
        isKept: Bool = true,
        sizeCm: Double? = nil,
        origin: HitOrigin = .watch,
        coordinate: GeoCoordinate? = nil
    ) throws -> Hit {
        guard let trip = try fetchTrip(id: tripID) else {
            throw RepositoryError.tripNotFound(tripID)
        }
        if trip.isLogicallyDeleted {
            throw RepositoryError.tripDeleted(tripID)
        }
        if origin != .manual, trip.state != .active {
            throw RepositoryError.tripNotActive(tripID)
        }
        // Hit の timeZoneID は Trip と揃える（§2.3: 通常は Trip と同一）。
        let hit = Hit(
            tripID: tripID,
            speciesID: speciesID,
            caughtAt: caughtAt,
            timeZoneID: trip.timeZoneID,
            isKept: isKept,
            sizeCm: sizeCm,
            origin: origin,
            latitude: coordinate?.latitude,
            longitude: coordinate?.longitude
        )
        context.insert(hit)
        let speciesChanged = trip.currentSpeciesID != speciesID
        if speciesChanged {
            trip.currentSpeciesID = speciesID
            trip.updatedAt = Date()
        }
        try context.save()
        emit(.hit(HitDTO(hit)))
        if speciesChanged {
            emit(.trip(TripDTO(trip)))
        }
        return hit
    }

    /// 指定釣行の Hit 一覧（論理削除済みを含む。並びはヒット時刻昇順）。
    /// 集計には Domain 層（`CatchStats`）が有効分だけを数える。
    public func hits(tripID: UUID) throws -> [Hit] {
        let descriptor = FetchDescriptor<Hit>(
            predicate: #Predicate { $0.tripID == tripID },
            sortBy: [SortDescriptor(\.caughtAt, order: .forward)]
        )
        return try context.fetch(descriptor)
    }

    public func hit(id: UUID) throws -> Hit? {
        try fetchHit(id: id)
    }

    /// キープ/リリースの切替（決定事項B）。
    ///
    /// 総数は変わらず、キープ数だけが増減する。切替は通常のメタ編集として
    /// `updatedAt` を更新し、同期では最終更新優先で伝播する（§3.5）。
    @discardableResult
    public func setHitKept(hitID: UUID, isKept: Bool) throws -> Hit? {
        guard let hit = try fetchHit(id: hitID), !hit.isLogicallyDeleted else { return nil }
        hit.isKept = isKept
        hit.updatedAt = Date()
        try context.save()
        emit(.hit(HitDTO(hit)))
        return hit
    }

    /// Undo: 最後の有効 Hit を論理削除する（§2.6）。
    ///
    /// 対象選定は `Undo.target(in:)`（魚種を問わず最後のヒット）。
    /// 戻り値は論理削除された Hit で、UI はこの `speciesID` から
    /// 「減った魚種名」を解決して一瞬表示する（要件定義の決定）。
    @discardableResult
    public func undoLastHit(tripID: UUID) throws -> Hit? {
        let all = try hits(tripID: tripID)
        guard let target = Undo.target(in: all) else { return nil }
        target.isLogicallyDeleted = true
        target.updatedAt = Date()
        try context.save()
        emit(.hit(HitDTO(target)))
        return target
    }

    /// 現在の魚種（カウンター主表示の魚種）の復元。
    ///
    /// Trip に永続化された `currentSpeciesID` を返す（レビュー 1-1）。
    /// フィールドが未設定（旧データ等）の場合のみ、最後の有効 Hit の魚種から
    /// 導出するフォールバックを使う。どちらも無い場合は nil
    /// （＝まだ魚種が選ばれていない）。
    public func currentSpeciesID(forTrip tripID: UUID) throws -> UUID? {
        if let trip = try fetchTrip(id: tripID), let current = trip.currentSpeciesID {
            return current
        }
        let all = try hits(tripID: tripID)
        return Undo.target(in: all)?.speciesID
    }

    /// 魚種切替（現在魚種の変更）を永続化する（レビュー 1-1）。
    ///
    /// 切替は「次の +1 が使う魚種の選択」であると同時に永続化イベントであり、
    /// 切替直後・初ヒット前にアプリが再起動しても選択は失われない。
    /// Undo で最後の Hit が消えても選択は巻き戻らない（選択は Hit から
    /// 導出するものではなく、独立した状態として保持するため）。
    @discardableResult
    public func setCurrentSpecies(tripID: UUID, speciesID: UUID) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.currentSpeciesID = speciesID
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    // MARK: - 事後修正（履歴詳細／iPhone 側の責務。レビュー 1-2）

    /// 任意の Hit を論理削除する（事後修正の「ヒットの削除」）。
    ///
    /// `undoLastHit` が「最後の1件」専用なのに対し、こちらは履歴詳細から
    /// 任意の1件を消すための API。物理削除はしない（同期で削除が伝播する）。
    @discardableResult
    public func deleteHit(hitID: UUID) throws -> Hit? {
        guard let hit = try fetchHit(id: hitID), !hit.isLogicallyDeleted else { return nil }
        hit.isLogicallyDeleted = true
        hit.updatedAt = Date()
        try context.save()
        emit(.hit(HitDTO(hit)))
        return hit
    }

    /// Hit の魚種を変更する（事後修正）。総数・キープ数は変わらず、
    /// 魚種別の内訳だけが移る。
    @discardableResult
    public func setHitSpecies(hitID: UUID, speciesID: UUID) throws -> Hit? {
        guard let hit = try fetchHit(id: hitID), !hit.isLogicallyDeleted else { return nil }
        hit.speciesID = speciesID
        hit.updatedAt = Date()
        try context.save()
        emit(.hit(HitDTO(hit)))
        return hit
    }

    /// Hit のサイズを設定する（事後修正）。内部保存は常に cm（§2.3）。
    /// nil を渡すとサイズ未記録に戻す。
    @discardableResult
    public func setHitSize(hitID: UUID, sizeCm: Double?) throws -> Hit? {
        guard let hit = try fetchHit(id: hitID), !hit.isLogicallyDeleted else { return nil }
        hit.sizeCm = sizeCm
        hit.updatedAt = Date()
        try context.save()
        emit(.hit(HitDTO(hit)))
        return hit
    }

    /// 直近のキープ中 Hit をリリースに切り替える（決定事項Bの対象選定ヘルパー）。
    ///
    /// 対象は「論理削除されておらず、キープ中（isKept = true）のうち
    /// ヒット時刻が最も新しい1件」。選定基準は Undo と同じ
    /// （caughtAt → createdAt → id）で決定的に選ぶ。
    /// 対象がなければ nil。総数は変わらず、キープ数だけが1減る。
    @discardableResult
    public func releaseMostRecentKeptHit(tripID: UUID) throws -> Hit? {
        let all = try hits(tripID: tripID)
        let kept = all.filter { !$0.isLogicallyDeleted && $0.isKept }
        guard let target = kept.max(by: { lhs, rhs in
            if lhs.caughtAt != rhs.caughtAt { return lhs.caughtAt < rhs.caughtAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }) else { return nil }
        return try setHitKept(hitID: target.id, isKept: false)
    }

    /// 釣行メモを編集する（事後修正）。
    @discardableResult
    public func updateTripMemo(tripID: UUID, memo: String) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.memo = memo
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 釣行種別を変更する（事後修正。履歴詳細で船／堤防／管理釣り場を付け直す）。
    ///
    /// 種別は潮分析の対象判定（管理釣り場の除外）に使うため、開始時に
    /// Watch 側で固定された値を後から直せる必要がある（フェーズA-2）。
    @discardableResult
    public func updateTripKind(tripID: UUID, kind: TripKind) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.kind = kind
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 開始時 GPS 座標を後追いで記録する（要件 M7b）。
    ///
    /// 釣行開始のタイミングでは位置の取得が間に合わない（許可ダイアログの
    /// 応答待ち・fix の取得待ち）ため、開始は座標なしで即座に行い、
    /// 取得でき次第ここで埋める。開始操作を位置取得でブロックしないための
    /// 分離であり、座標は「開始時の1回取得」の値だけを受け付ける前提。
    /// 座標は端末内のみに保存し、共有画像・CSV には含めない（モデルの doc 参照）。
    @discardableResult
    public func updateTripCoordinates(
        tripID: UUID,
        latitude: Double,
        longitude: Double
    ) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.latitude = latitude
        trip.longitude = longitude
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 潮汐スナップショットを後追いで更新する（§4.3）。
    ///
    /// キャッシュ未取得で開始した釣行について、取得でき次第スナップショットを
    /// 埋めるための書き込み口。nil を渡すと未取得の状態に戻す。
    @discardableResult
    public func updateTripTideSnapshot(tripID: UUID, snapshot: TideSnapshot?) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.tideSnapshot = snapshot
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    // MARK: - 魚種マスタ（Species）

    /// 選択候補に出せる魚種（論理削除済みを除く）。
    /// 表示順の並び替えは `SpeciesOrdering`（頻度順／50音順／手動順）で行う。
    public func speciesCandidates() throws -> [Species] {
        let descriptor = FetchDescriptor<Species>(
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        return try context.fetch(descriptor).filter { !$0.isLogicallyDeleted }
    }

    /// ID で魚種を引く。**論理削除済みも対象に含める**。
    ///
    /// 削除された魚種でもレコード自体は残るため、過去 Hit の表示名は常に解決できる
    /// （§2.4）。履歴表示・Undo のフィードバック表示はこちらを使う。
    public func speciesIncludingDeleted(id: UUID) throws -> Species? {
        try fetchSpecies(id: id)
    }

    /// 表示名の解決（論理削除済みの魚種でも名前を返す）。
    public func speciesName(id: UUID) throws -> String? {
        try fetchSpecies(id: id)?.name
    }

    /// 魚種を追加する。
    ///
    /// ID・名前の一意性はアプリ層で担保する方針（§2.7）のため、
    /// 同名の有効な魚種が既にあれば新規作成せず既存を返す。
    @discardableResult
    public func addSpecies(name: String) throws -> Species {
        if let existing = try speciesWithName(name) {
            return existing
        }
        let maxOrder = try speciesCandidates().map(\.sortOrder).max() ?? -1
        let species = Species(name: name, sortOrder: maxOrder + 1)
        context.insert(species)
        try context.save()
        emit(.species(SpeciesDTO(species)))
        return species
    }

    /// 魚種を改名する。
    ///
    /// Hit は speciesID 参照のため、ここで `name` を変えるだけで
    /// **過去の全記録の表示名に自動で反映される**（文字列のコピーは存在しない）。
    ///
    /// 重複チェック（レビュー 5-3）: 別の有効な魚種と同名への改名は拒否し、
    /// nil を返す（名前は変更されない）。追加・改名・プリセット投入の
    /// 全経路で `speciesWithName` の一意性チェックを共有する。
    @discardableResult
    public func renameSpecies(id: UUID, to newName: String) throws -> Species? {
        guard let species = try fetchSpecies(id: id), !species.isLogicallyDeleted else { return nil }
        if try speciesWithName(newName, excludingID: id) != nil {
            return nil
        }
        species.name = newName
        species.updatedAt = Date()
        try context.save()
        emit(.species(SpeciesDTO(species)))
        return species
    }

    /// 魚種を論理削除する。
    ///
    /// 削除の意味論（§2.4）:
    /// - 選択候補（本命・魚種切替リスト）からは外れる（`speciesCandidates()` が除外する）
    /// - 進行中 Trip がその魚種を参照中でも、カウントは継続できる（名前解決は残レコードで行う）
    /// - 過去 Hit の履歴表示は壊れない（レコードが残り、名前が引ける）
    @discardableResult
    public func deleteSpecies(id: UUID) throws -> Species? {
        guard let species = try fetchSpecies(id: id), !species.isLogicallyDeleted else { return nil }
        species.isLogicallyDeleted = true
        species.updatedAt = Date()
        try context.save()
        emit(.species(SpeciesDTO(species)))
        return species
    }

    /// 地域プリセットを投入する（重複投入防止つき）。
    ///
    /// 既に同名の魚種があれば（由来・論理削除済みを問わず）再投入しない
    /// （レビュー 5-3）。ユーザーが手動で同名魚種を追加済みの場合に
    /// プリセット側で同名が二重にできるのを防ぎ、かつユーザーが消した
    /// 魚種が再投入で「復活」してしまわないようにするため。
    /// 戻り値は今回新規に投入された魚種。
    @discardableResult
    public func seedSpeciesPresets(
        _ items: [SpeciesPresetItem],
        regionPresetID: String
    ) throws -> [Species] {
        let descriptor = FetchDescriptor<Species>()
        let existing = try context.fetch(descriptor)
        let existingNames = Set(existing.map(\.name))
        let newItems = items.filter { !existingNames.contains($0.name) }
        guard !newItems.isEmpty else { return [] }

        let created = SpeciesPresets.makeSpecies(from: newItems, regionPresetID: regionPresetID)
        for species in created {
            context.insert(species)
        }
        try context.save()
        for species in created {
            emit(.species(SpeciesDTO(species)))
        }
        return created
    }

    /// 全データ削除後のプリセット再投入専用（通常の初期投入は `seedSpeciesPresets`）。
    ///
    /// `seedSpeciesPresets` は「ユーザーが消した魚種を復活させない」ため
    /// 論理削除済みの同名魚種を再投入しない設計だが、全データ削除では
    /// 削除自体がユーザーの明示操作であり、削除後に候補が空で詰まるのを
    /// 防ぐ必要がある。そこで本メソッドは、同名の論理削除済みプリセット
    /// 魚種を**復活**（isLogicallyDeleted = false）させ、存在しないものは
    /// 新規作成する。復活・作成のどちらも同期スナップショットを発火する。
    /// カスタム魚種は対象に含めない（プリセット項目にある名前だけを扱う）。
    @discardableResult
    public func reseedSpeciesPresets(
        _ items: [SpeciesPresetItem],
        regionPresetID: String
    ) throws -> [Species] {
        let all = try context.fetch(FetchDescriptor<Species>())
        var revived: [Species] = []
        var missing: [SpeciesPresetItem] = []
        for item in items {
            // 復活対象は「同名かつプリセット由来（regionPresetID 一致）」を
            // 優先する（レビュー 小-2）。同名のカスタム魚種（論理削除済み）
            // が先にヒットしてプリセットの代わりに復活するのを防ぐ。
            let existing = all.first(where: {
                $0.name == item.name && $0.regionPresetID == regionPresetID
            }) ?? all.first(where: { $0.name == item.name })
            if let existing {
                if existing.isLogicallyDeleted {
                    existing.isLogicallyDeleted = false
                    existing.updatedAt = Date()
                    revived.append(existing)
                }
            } else {
                missing.append(item)
            }
        }
        let created = SpeciesPresets.makeSpecies(from: missing, regionPresetID: regionPresetID)
        for species in created {
            context.insert(species)
        }
        guard !revived.isEmpty || !created.isEmpty else { return [] }
        try context.save()
        for species in revived + created {
            emit(.species(SpeciesDTO(species)))
        }
        return revived + created
    }

    /// プリセット由来で一度も使われていない魚種を論理削除する
    /// （2026-12-11 実機フィードバック項目7: 初期プリセット廃止への移行措置）。
    ///
    /// 新規インストールではプリセットを投入しない方針に変えたため、既存
    /// インストールに残ったプリセット魚種のうち、ヒット実績が1件もない
    /// ものを候補から外す。実績のある魚種とカスタム魚種（regionPresetID が
    /// nil または不一致）は対象にしない。論理削除のため、過去表示の名前
    /// 解決は壊れず、同期でも削除として伝播する。
    /// 戻り値は今回論理削除した魚種。
    @discardableResult
    public func deleteUnusedPresetSpecies(regionPresetID: String) throws -> [Species] {
        // 「未使用」はヒット実績だけでなく、釣行の現在魚種（本命）としての
        // 参照も含む（独立レビュー 中 指摘: 進行中釣行の現在魚種を消すと
        // Watch の候補と現在魚種が不整合になる）。
        var usedIDs = Set(try allValidHits().map(\.speciesID))
        let trips = try context.fetch(FetchDescriptor<Trip>()).filter { !$0.isLogicallyDeleted }
        usedIDs.formUnion(trips.compactMap(\.currentSpeciesID))
        let targets = try context.fetch(FetchDescriptor<Species>()).filter {
            $0.regionPresetID == regionPresetID && !$0.isLogicallyDeleted && !usedIDs.contains($0.id)
        }
        guard !targets.isEmpty else { return [] }
        for species in targets {
            species.isLogicallyDeleted = true
            species.updatedAt = Date()
        }
        try context.save()
        for species in targets {
            emit(.species(SpeciesDTO(species)))
        }
        return targets
    }

    /// プリセット改定（18種 → 3種）への移行措置の結果。
    public struct PresetRevisionResult {
        /// 今回論理削除した旧プリセット魚種。
        public let deleted: [Species]
        /// 今回候補に復帰・新規投入した新プリセット魚種
        /// （復活＋新規作成＋並び順を正規化した存続魚種）。
        public let restored: [Species]
    }

    /// 日本プリセットの改定（18種 → 3種）を既存データへ適用する
    /// （2026-12-12 ユーザー指示: 「プリセットは3種類（アジ・マダイ・
    /// アオリイカ）でいい」）。
    ///
    /// 処理内容:
    /// 1. **旧プリセットの整理**: プリセット由来（regionPresetID 一致）で
    ///    旧18種リストに載り、新3種に含まれない魚種を論理削除する。
    ///    ヒット実績の有無は問わない（ユーザーの明示指示）。論理削除のため
    ///    過去 Hit の履歴表示の名前解決は壊れず、同期でも削除として伝播する。
    ///    ユーザーが改名したプリセット魚種（旧リストに無い名前）は
    ///    「ユーザーの魚種」とみなして対象にしない。カスタム魚種
    ///    （regionPresetID が nil または不一致）には触れない。
    /// 2. **新プリセットの保証**: 新3種が候補に揃うようにする。同名の有効な
    ///    魚種（由来問わず）があればそのまま使う。前ラウンドの移行で
    ///    論理削除されたプリセット由来の同名魚種は復活させる。同名が
    ///    カスタム魚種として論理削除済みのだけの場合は、ユーザーの削除を
    ///    尊重して復活も新規作成もしない。
    ///
    /// 空のストア（新規インストール相当）で呼ぶと新3種の投入だけが行われ、
    /// 初期投入もこのメソッドで兼ねる。冪等（2回目は変更なし）。
    @discardableResult
    public func reviseJapanPresets() throws -> PresetRevisionResult {
        let regionPresetID = SpeciesPresets.japanRegionID
        let newItems = SpeciesPresets.japan
        let newNames = Set(newItems.map(\.name))
        let legacyNames = SpeciesPresets.japanLegacyNames
        let all = try context.fetch(FetchDescriptor<Species>())

        // 1. 旧プリセットの整理（実績の有無を問わず論理削除）
        var deleted: [Species] = []
        for species in all
        where species.regionPresetID == regionPresetID
            && !species.isLogicallyDeleted
            && legacyNames.contains(species.name)
            && !newNames.contains(species.name) {
            species.isLogicallyDeleted = true
            species.updatedAt = Date()
            deleted.append(species)
        }

        // 2. 新プリセットの保証（復活 or 新規作成）
        var restored: [Species] = []
        for item in newItems {
            let sameName = all.filter { $0.name == item.name }
            if let live = sameName.first(where: { !$0.isLogicallyDeleted }) {
                // 有効な同名魚種がある（由来問わずそれを使う）。
                // プリセット由来の場合は並び順だけ新リストに合わせて
                // 正規化する（旧リストの sortOrder のままだと、新規作成
                // される魚種と値が衝突する。独立レビュー 中-1）。
                // カスタム魚種の並び順には触れない。
                if live.regionPresetID == regionPresetID && live.sortOrder != item.sortOrder {
                    live.sortOrder = item.sortOrder
                    live.updatedAt = Date()
                    restored.append(live)
                }
                continue
            }
            if let presetOrigin = sameName.first(where: {
                $0.regionPresetID == regionPresetID && $0.isLogicallyDeleted
            }) {
                presetOrigin.isLogicallyDeleted = false
                presetOrigin.sortOrder = item.sortOrder
                presetOrigin.updatedAt = Date()
                restored.append(presetOrigin)
            } else if sameName.isEmpty {
                let created = Species(
                    name: item.name,
                    sortOrder: item.sortOrder,
                    regionPresetID: regionPresetID
                )
                context.insert(created)
                restored.append(created)
            }
            // 同名がカスタム魚種（論理削除済み）だけの場合は何もしない。
        }

        guard !deleted.isEmpty || !restored.isEmpty else {
            return PresetRevisionResult(deleted: [], restored: [])
        }
        try context.save()
        for species in deleted + restored {
            emit(.species(SpeciesDTO(species)))
        }
        return PresetRevisionResult(deleted: deleted, restored: restored)
    }

    // MARK: - フィールドマスタ（Field）

    /// 選択候補に出せるフィールド（論理削除済みを除く、sortOrder 昇順）。
    public func fields() throws -> [Field] {
        let descriptor = FetchDescriptor<Field>(
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        return try context.fetch(descriptor).filter { !$0.isLogicallyDeleted }
    }

    /// ID でフィールドを引く。**論理削除済みも対象に含める**。
    ///
    /// 削除されたフィールドでもレコード自体は残るため、過去 Trip の
    /// 表示名は常に解決できる（Species と同じ）。
    public func field(id: UUID) throws -> Field? {
        try fetchField(id: id)
    }

    /// 表示名の解決（論理削除済みのフィールドでも名前を返す）。
    public func fieldName(id: UUID) throws -> String? {
        try fetchField(id: id)?.name
    }

    /// フィールドを追加する。
    ///
    /// ID・名前の一意性はアプリ層で担保する方針（§2.7）のため、
    /// 同名の有効なフィールドが既にあれば新規作成せず既存を返す
    /// （`addSpecies` と同じ）。`kind` は潮分析用の種別マッピングで、
    /// ユーザー追加では通常 nil。
    @discardableResult
    public func addField(name: String, kind: TripKind? = nil) throws -> Field {
        if let existing = try fieldWithName(name) {
            return existing
        }
        let maxOrder = try fields().map(\.sortOrder).max() ?? -1
        let field = Field(name: name, sortOrder: maxOrder + 1, kind: kind)
        context.insert(field)
        try context.save()
        emit(.field(FieldDTO(field)))
        return field
    }

    /// フィールドを改名する。
    ///
    /// Trip は fieldID 参照のため、ここで `name` を変えるだけで
    /// **過去の全記録の表示名に自動で反映される**（`renameSpecies` と同じ）。
    ///
    /// 重複チェック: 別の有効なフィールドと同名への改名は拒否し、
    /// nil を返す（名前は変更されない）。
    @discardableResult
    public func renameField(id: UUID, to newName: String) throws -> Field? {
        guard let field = try fetchField(id: id), !field.isLogicallyDeleted else { return nil }
        if try fieldWithName(newName, excludingID: id) != nil {
            return nil
        }
        field.name = newName
        field.updatedAt = Date()
        try context.save()
        emit(.field(FieldDTO(field)))
        return field
    }

    /// フィールドを論理削除する。
    ///
    /// 削除の意味論（Species と同じ）:
    /// - 選択候補（開始時のフィールド選択リスト）からは外れる
    /// - 過去 Trip の履歴表示は壊れない（レコードが残り、名前が引ける）
    @discardableResult
    public func deleteField(id: UUID) throws -> Field? {
        guard let field = try fetchField(id: id), !field.isLogicallyDeleted else { return nil }
        field.isLogicallyDeleted = true
        field.updatedAt = Date()
        try context.save()
        emit(.field(FieldDTO(field)))
        return field
    }

    /// 日本プリセット（`FieldPresets.japan`）を投入する（重複投入防止つき）。
    ///
    /// 既に同名のフィールドがあれば（由来・論理削除済みを問わず）再投入しない
    /// （`seedSpeciesPresets` と同じ規則）。ユーザーが手動で同名フィールドを
    /// 追加済みの場合に二重になるのを防ぎ、かつユーザーが消したプリセットが
    /// 再投入で「復活」してしまわないようにするため。
    /// 戻り値は今回新規に投入されたフィールド。
    @discardableResult
    public func seedFieldPresets() throws -> [Field] {
        let descriptor = FetchDescriptor<Field>()
        let existing = try context.fetch(descriptor)
        let existingNames = Set(existing.map(\.name))
        let newItems = FieldPresets.japan.filter { !existingNames.contains($0.name) }
        guard !newItems.isEmpty else { return [] }

        let created = FieldPresets.makeFields(from: newItems, presetID: FieldPresets.japanGroupID)
        for field in created {
            context.insert(field)
        }
        try context.save()
        for field in created {
            emit(.field(FieldDTO(field)))
        }
        return created
    }

    /// 釣行へフィールドを割り当てる（事後付け替え）。`fieldID` に nil を
    /// 渡すと未設定に戻す（`assignPlace` と同じ作り）。
    ///
    /// フィールドが種別（kind）を持っていれば、釣行の kind もその kind に
    /// 追随させる（実機フィードバック項目27: 釣行詳細の種別セグメントを
    /// 削除し、種別はフィールド側から決まる形に一本化。Watch 開始時の
    /// 規則＝選択フィールドの kind → trip.kind と揃える）。
    /// kind を持たないフィールドへの付け替え、および未設定化（nil）では
    /// trip.kind を変更しない。
    @discardableResult
    public func setTripField(tripID: UUID, fieldID: UUID?) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        trip.fieldID = fieldID
        if let fieldID, let field = try fetchField(id: fieldID), let fieldKind = field.kind {
            trip.kind = fieldKind
        }
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    // MARK: - 場所（Place）

    /// 場所マスタの一覧（論理削除済みを除く）。
    public func places() throws -> [Place] {
        let descriptor = FetchDescriptor<Place>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        return try context.fetch(descriptor).filter { !$0.isLogicallyDeleted }
    }

    public func place(id: UUID) throws -> Place? {
        try fetchPlace(id: id)
    }

    /// 場所を作成する（履歴詳細での後付けフロー。M7b）。
    /// 座標は、その場所を初めて付けた釣行の座標を代表点として保持する（§2.5）。
    @discardableResult
    public func createPlace(
        name: String,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) throws -> Place {
        let place = Place(name: name, latitude: latitude, longitude: longitude)
        context.insert(place)
        try context.save()
        emit(.place(PlaceDTO(place)))
        return place
    }

    /// 場所を名前で find-or-create する（実機フィードバック項目28:
    /// 場所は一覧から選ばず、名前の直接入力に一本化したための受け口）。
    ///
    /// 同名の有効な場所が既にあれば新規作成せず既存を返す（`addSpecies` /
    /// `addField` と同じ一意性の扱い）。論理削除済みの同名場所は再利用せず
    /// 新規作成する。既存を返す場合は作成ではないため、同期スナップショットは
    /// 発火しない（新規作成時は `createPlace` と同じく発火する）。
    @discardableResult
    public func findOrCreatePlace(
        name: String,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) throws -> Place {
        if let existing = try placeWithName(name) {
            return existing
        }
        return try createPlace(name: name, latitude: latitude, longitude: longitude)
    }

    /// 釣行へ場所を割り当てる（後付け）。`placeID` に nil を渡すと未設定に戻す。
    /// 割り当て／解除のたびに `placeAssignedAt` も同じ時刻で進める
    /// （項目30: placeID のフィールド単位の最終更新優先の基準時刻）。
    @discardableResult
    public func assignPlace(placeID: UUID?, toTrip tripID: UUID) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isLogicallyDeleted else { return nil }
        let now = Date()
        trip.placeID = placeID
        trip.placeAssignedAt = now
        trip.updatedAt = now
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    // MARK: - 内部

    private func emit(_ payload: SyncPayload) {
        onRecordChange?(payload)
    }

    private func fetchTrip(id: UUID) throws -> Trip? {
        let descriptor = FetchDescriptor<Trip>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    private func fetchHit(id: UUID) throws -> Hit? {
        let descriptor = FetchDescriptor<Hit>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    private func fetchSpecies(id: UUID) throws -> Species? {
        let descriptor = FetchDescriptor<Species>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    /// 同名の有効な魚種を探す（名前の一意性チェックの共通実装。レビュー 5-3）。
    /// 追加・改名・プリセット投入の全経路でこの判定を共有する。
    private func speciesWithName(_ name: String, excludingID: UUID? = nil) throws -> Species? {
        try context.fetch(FetchDescriptor<Species>()).first {
            !$0.isLogicallyDeleted && $0.id != excludingID && $0.name == name
        }
    }

    private func fetchPlace(id: UUID) throws -> Place? {
        let descriptor = FetchDescriptor<Place>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    /// 同名の有効な場所を探す（名前の一意性チェックの共通実装）。
    /// 項目28以前のフローは同名でも常時新規作成していたため、実機には
    /// 同名の有効な場所が複数存在し得る。その場合の再利用先を決定的にする
    /// ため、`places()` と同じく `createdAt` 昇順で最も古いものを返す
    /// （レビュー中-1）。
    private func placeWithName(_ name: String) throws -> Place? {
        let descriptor = FetchDescriptor<Place>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        return try context.fetch(descriptor).first {
            !$0.isLogicallyDeleted && $0.name == name
        }
    }

    private func fetchField(id: UUID) throws -> Field? {
        let descriptor = FetchDescriptor<Field>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    /// 同名の有効なフィールドを探す（名前の一意性チェックの共通実装。
    /// `speciesWithName` と同じ）。追加・改名・プリセット投入の全経路で共有する。
    private func fieldWithName(_ name: String, excludingID: UUID? = nil) throws -> Field? {
        try context.fetch(FetchDescriptor<Field>()).first {
            !$0.isLogicallyDeleted && $0.id != excludingID && $0.name == name
        }
    }
}

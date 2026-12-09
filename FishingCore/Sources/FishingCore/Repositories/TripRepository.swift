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
    @discardableResult
    public func startTrip(
        kind: TripKind = .boat,
        keepLimit: Int? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        timeZoneID: String = TimeZone.current.identifier,
        startedAt: Date = Date()
    ) throws -> Trip {
        let trip = Trip(
            startedAt: startedAt,
            timeZoneID: timeZoneID,
            kind: kind,
            keepLimit: keepLimit,
            latitude: latitude,
            longitude: longitude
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
        let descriptor = FetchDescriptor<Trip>(
            predicate: #Predicate { $0.state == TripState.active && !$0.isDeleted },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
        )
        return try context.fetch(descriptor).first
    }

    /// 全 Trip（履歴表示用）。論理削除済みは既定で除く。
    public func allTrips(includeDeleted: Bool = false) throws -> [Trip] {
        let descriptor = FetchDescriptor<Trip>(
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
        )
        let trips = try context.fetch(descriptor)
        return includeDeleted ? trips : trips.filter { !$0.isDeleted }
    }

    public func trip(id: UUID) throws -> Trip? {
        try fetchTrip(id: id)
    }

    /// 釣行を終了する（state = finished、endedAt を記録）。即時 save。
    @discardableResult
    public func finishTrip(tripID: UUID, endedAt: Date = Date()) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isDeleted else { return nil }
        trip.state = .finished
        trip.endedAt = endedAt
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    /// 釣行を論理削除する（履歴からの削除。物理削除は v1 では行わない。§2.1）。
    @discardableResult
    public func deleteTrip(tripID: UUID) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isDeleted else { return nil }
        trip.isDeleted = true
        trip.updatedAt = Date()
        try context.save()
        emit(.trip(TripDTO(trip)))
        return trip
    }

    // MARK: - ヒット（Hit）

    /// +1（ヒット追加）。**追加と同時に save する**（即時永続化。§1.4）。
    ///
    /// `speciesID` は「いま選択中の魚種」を呼び出し側が渡す。魚種切替は永続化対象の
    /// 状態ではなく、次の +1 が使う魚種の選択として扱う（現在魚種の復元については
    /// `currentSpeciesID(forTrip:)` のコメントを参照）。
    @discardableResult
    public func addHit(
        tripID: UUID,
        speciesID: UUID,
        caughtAt: Date = Date(),
        isKept: Bool = true,
        sizeCm: Double? = nil,
        origin: HitOrigin = .watch
    ) throws -> Hit {
        // Hit の timeZoneID は Trip と揃える（§2.3: 通常は Trip と同一）。
        let trip = try fetchTrip(id: tripID)
        let hit = Hit(
            tripID: tripID,
            speciesID: speciesID,
            caughtAt: caughtAt,
            timeZoneID: trip?.timeZoneID ?? TimeZone.current.identifier,
            isKept: isKept,
            sizeCm: sizeCm,
            origin: origin
        )
        context.insert(hit)
        try context.save()
        emit(.hit(HitDTO(hit)))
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
        guard let hit = try fetchHit(id: hitID), !hit.isDeleted else { return nil }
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
        target.isDeleted = true
        target.updatedAt = Date()
        try context.save()
        emit(.hit(HitDTO(target)))
        return target
    }

    /// 現在の魚種（カウンター主表示の魚種）の復元。
    ///
    /// 技術設計書 §2.2 は Trip に「現在魚種」フィールドを持たない設計のため、
    /// 最後の有効 Hit の魚種から導出する。ヒットがまだ無い釣行では nil
    /// （本命の選択はアプリ実行中の UI 状態として保持し、初ヒットで Hit 側に残る）。
    public func currentSpeciesID(forTrip tripID: UUID) throws -> UUID? {
        let all = try hits(tripID: tripID)
        return Undo.target(in: all)?.speciesID
    }

    // MARK: - 魚種マスタ（Species）

    /// 選択候補に出せる魚種（論理削除済みを除く）。
    /// 表示順の並び替えは `SpeciesOrdering`（頻度順／50音順／手動順）で行う。
    public func speciesCandidates() throws -> [Species] {
        let descriptor = FetchDescriptor<Species>(
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        return try context.fetch(descriptor).filter { !$0.isDeleted }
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
        if let existing = try speciesCandidates().first(where: { $0.name == name }) {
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
    @discardableResult
    public func renameSpecies(id: UUID, to newName: String) throws -> Species? {
        guard let species = try fetchSpecies(id: id), !species.isDeleted else { return nil }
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
        guard let species = try fetchSpecies(id: id), !species.isDeleted else { return nil }
        species.isDeleted = true
        species.updatedAt = Date()
        try context.save()
        emit(.species(SpeciesDTO(species)))
        return species
    }

    /// 地域プリセットを投入する（重複投入防止つき）。
    ///
    /// 既に同プリセット由来・同名の魚種があれば（論理削除済みでも）再投入しない。
    /// 論理削除済みを含めて判定するのは、ユーザーが消した魚種が
    /// 再投入で「復活」してしまわないようにするため。
    /// 戻り値は今回新規に投入された魚種。
    @discardableResult
    public func seedSpeciesPresets(
        _ items: [SpeciesPresetItem],
        regionPresetID: String
    ) throws -> [Species] {
        let descriptor = FetchDescriptor<Species>()
        let existing = try context.fetch(descriptor)
            .filter { $0.regionPresetID == regionPresetID }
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

    // MARK: - 場所（Place）

    /// 場所マスタの一覧（論理削除済みを除く）。
    public func places() throws -> [Place] {
        let descriptor = FetchDescriptor<Place>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        return try context.fetch(descriptor).filter { !$0.isDeleted }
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

    /// 釣行へ場所を割り当てる（後付け）。`placeID` に nil を渡すと未設定に戻す。
    @discardableResult
    public func assignPlace(placeID: UUID?, toTrip tripID: UUID) throws -> Trip? {
        guard let trip = try fetchTrip(id: tripID), !trip.isDeleted else { return nil }
        trip.placeID = placeID
        trip.updatedAt = Date()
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

    private func fetchPlace(id: UUID) throws -> Place? {
        let descriptor = FetchDescriptor<Place>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }
}

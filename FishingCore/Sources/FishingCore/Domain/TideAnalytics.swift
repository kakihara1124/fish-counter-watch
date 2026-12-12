import Foundation

/// 分析タブ（iPhone）向けの高度分析（フェーズB-2）。純粋関数群。
///
/// 対象: 潮まわり別集計、転流点ヒット分布、潮×時間帯クロス集計、
/// 実績カレンダー、類似条件デイ・リファレンス、場所別集計、
/// 魚種別サイズベスト記録。
///
/// 集計の原則（`TripAnalytics` と共通）:
/// - 対象は「論理削除されていない Hit」だけ（`CatchStats` と同じ意味論）
/// - ゼロ釣行（ヒット0件の釣行）も釣行数に数える
/// - 日付・時刻の区切りは各レコードが保持するタイムゾーン基準（§2.8）
/// - 予測・断定・おすすめはしない。ここが返すのは事実の集計値だけ
///
/// 潮分析固有の原則:
/// - 管理釣り場は潮分析から除外する（要件 S7 / §2.2）。判定は
///   `Trip.kind == .pond` に加え、フィールド種別が pond の釣行も除外する。
///   フィールドの種別解決は呼び出し側の責務で、pond なフィールドの ID 集合を
///   `pondFieldIDs` として渡す（名前解決を呼び出し側に寄せる既存流儀と同じ）。
/// - 潮スナップショット（`Trip.tideSnapshot`）が無い釣行は潮分析の対象外とし、
///   黙って他の区分に混ぜない。スナップショットは開始日分のみ保持される
///   既存方針（翌日以降は表示時再取得）のため、日跨ぎ釣行の翌日以降の
///   ヒットは転流点・潮位相の判定材料が無く、判定不能として扱う。
public enum TideAnalytics {

    // MARK: - 共通

    /// 潮分析から除外すべき釣行か（管理釣り場）。
    public static func isPondTrip(_ trip: Trip, pondFieldIDs: Set<UUID> = []) -> Bool {
        if trip.kind == .pond { return true }
        if let fieldID = trip.fieldID, pondFieldIDs.contains(fieldID) { return true }
        return false
    }

    /// 釣行 ID → 有効ヒット数（対象 Trip に属するものだけ）。
    private static func countByTrip(trips: [Trip], hits: [Hit]) -> [UUID: Int] {
        let tripIDs = Set(trips.map(\.id))
        var result: [UUID: Int] = [:]
        for hit in CatchStats.validHits(hits) where tripIDs.contains(hit.tripID) {
            result[hit.tripID, default: 0] += 1
        }
        return result
    }

    // MARK: - 潮まわり別

    /// 潮まわり（大潮／中潮／小潮／長潮／若潮）別の釣行数・総匹数・1回平均。
    public struct TideNameTotal: Equatable {
        public var tideName: String
        /// その潮まわりの釣行数（ゼロ釣行を含む）。
        public var tripCount: Int
        /// その潮まわりの総匹数（その釣行に属する有効 Hit）。
        public var totalCount: Int
        /// 1釣行あたり平均（総匹数 ÷ 釣行数）。
        public var averagePerTrip: Double

        public init(tideName: String, tripCount: Int, totalCount: Int, averagePerTrip: Double) {
            self.tideName = tideName
            self.tripCount = tripCount
            self.totalCount = totalCount
            self.averagePerTrip = averagePerTrip
        }
    }

    /// 潮まわり名の表示順（暦の並び）。
    private static let tideNameOrder = ["大潮", "中潮", "小潮", "長潮", "若潮"]

    /// 潮まわり別集計。
    ///
    /// 対象は「pond でなく、スナップショットに潮まわり名がある釣行」だけ。
    /// スナップショットが無い／潮まわり名が無い釣行は対象外（混ぜない）。
    /// 並びは潮まわり名の暦順（大潮→中潮→小潮→長潮→若潮）。
    /// 既知の5種以外の名前は末尾に名前順で付ける。
    public static func tideNameBreakdown(
        trips: [Trip], hits: [Hit], pondFieldIDs: Set<UUID> = []
    ) -> [TideNameTotal] {
        let eligible = trips.filter {
            !isPondTrip($0, pondFieldIDs: pondFieldIDs)
                && !(($0.tideSnapshot?.tideName ?? "").isEmpty)
        }
        let counts = countByTrip(trips: eligible, hits: hits)
        var buckets: [String: (trips: Int, total: Int)] = [:]
        for trip in eligible {
            guard let name = trip.tideSnapshot?.tideName else { continue }
            var bucket = buckets[name] ?? (trips: 0, total: 0)
            bucket.trips += 1
            bucket.total += counts[trip.id] ?? 0
            buckets[name] = bucket
        }
        return buckets
            .map { TideNameTotal(
                tideName: $0.key,
                tripCount: $0.value.trips,
                totalCount: $0.value.total,
                averagePerTrip: $0.value.trips > 0
                    ? Double($0.value.total) / Double($0.value.trips) : 0
            ) }
            .sorted { lhs, rhs in
                let li = tideNameOrder.firstIndex(of: lhs.tideName) ?? tideNameOrder.count
                let ri = tideNameOrder.firstIndex(of: rhs.tideName) ?? tideNameOrder.count
                if li != ri { return li < ri }
                return lhs.tideName < rhs.tideName
            }
    }

    // MARK: - 転流点ヒット分布

    /// 転流点（満潮／干潮）まわりのヒット分布の1バケット。
    ///
    /// バケットは転流点を中心とする1時間幅の半開区間: `offsetHour` が k の
    /// バケットは「転流点から k 時間−30分以上、k 時間＋30分未満」
    /// （下限含む・上限含まない）を表す
    /// （k=0 は転流点の30分前以上〜30分未満、k=-1 は転流点の 90分前以上〜30分前）。
    /// そのため転流点ちょうど+30分のヒットは k=0 ではなく k=+1 に入り、
    /// ちょうど−30分のヒットは k=0 に入る。
    /// 範囲は -3〜+3 で、それより外側のヒットはどのバケットにも入らない
    /// （−210分は k=−3 に入るが、+210分は範囲外になる）。
    public struct TurningPointBucket: Equatable {
        /// 満潮まわり／干潮まわり。
        public var eventKind: TideEventKind
        /// 転流点からの中心オフセット（時間。-3〜+3）。
        public var offsetHour: Int
        public var count: Int

        public init(eventKind: TideEventKind, offsetHour: Int, count: Int) {
            self.eventKind = eventKind
            self.offsetHour = offsetHour
            self.count = count
        }
    }

    /// 転流点ヒット分布の対象オフセット範囲（時間）。
    public static let turningPointOffsetRange = -3...3

    /// スナップショットの満干潮イベント列（時刻＋種別）。
    /// TideSnapshot は満潮・干潮を別フィールドで持つため、種別はフィールドから復元できる。
    private static func snapshotEvents(of trip: Trip) -> [(time: Date, kind: TideEventKind)] {
        guard let snapshot = trip.tideSnapshot else { return [] }
        var events: [(time: Date, kind: TideEventKind)] = []
        if let t = snapshot.highTide1 { events.append((t, .high)) }
        if let t = snapshot.highTide2 { events.append((t, .high)) }
        if let t = snapshot.lowTide1 { events.append((t, .low)) }
        if let t = snapshot.lowTide2 { events.append((t, .low)) }
        return events.sorted { $0.time < $1.time }
    }

    /// 転流点ヒット分布。
    ///
    /// 各ヒットについて、その釣行の満干潮イベントのうち最も近いイベントを
    /// 探し、符号付き経過時間（分）を1時間バケット（中心合わせ）に分布させる。
    /// 満潮まわり／干潮まわりは最も近いイベントの種別で区別する。
    /// イベントが取れない釣行（スナップショット無し／満干潮時刻なし）の
    /// ヒットは除外する。戻り値は常に 14 件（2種別 × -3〜+3時間、
    /// 満潮→干潮・オフセット昇順）。
    /// Trip の ID 引き。同一 ID が重複して渡されてもクラッシュしないよう
    /// 後勝ちで畳む（小-2 対応。他の集計の重複耐性に揃える）。
    private static func tripLookup(_ trips: [Trip]) -> [UUID: Trip] {
        Dictionary(trips.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    public static func turningPointDistribution(
        trips: [Trip], hits: [Hit], pondFieldIDs: Set<UUID> = []
    ) -> [TurningPointBucket] {
        let tripByID = tripLookup(trips)
        var counts: [String: Int] = [:]
        for hit in CatchStats.validHits(hits) {
            guard let trip = tripByID[hit.tripID],
                  !isPondTrip(trip, pondFieldIDs: pondFieldIDs) else { continue }
            let events = snapshotEvents(of: trip)
            guard let nearest = events.min(by: {
                abs($0.time.timeIntervalSince(hit.caughtAt))
                    < abs($1.time.timeIntervalSince(hit.caughtAt))
            }) else { continue }
            let offsetMinutes = hit.caughtAt.timeIntervalSince(nearest.time) / 60
            // 中心合わせバケット: ±30分を 0 とし、1時間ごとにずらす
            // （floor 除算で負側も対称に扱う）。
            let bucketIndex = Int(((offsetMinutes + 30) / 60).rounded(.down))
            guard turningPointOffsetRange.contains(bucketIndex) else { continue }
            let key = "\(nearest.kind.rawValue)|\(bucketIndex)"
            counts[key, default: 0] += 1
        }
        var result: [TurningPointBucket] = []
        for kind in [TideEventKind.high, TideEventKind.low] {
            for offset in turningPointOffsetRange {
                result.append(TurningPointBucket(
                    eventKind: kind,
                    offsetHour: offset,
                    count: counts["\(kind.rawValue)|\(offset)"] ?? 0
                ))
            }
        }
        return result
    }

    /// 転流点分布の範囲外ヒット数（中-2 対応）。
    ///
    /// 最も近い満干潮イベントはあるが、そのバケットが範囲（-3〜+3）外に
    /// なった有効ヒットの数。UI が「範囲外として分布に出ない量」を事実として
    /// 示すために返す。イベント自体が取れない釣行（スナップショット無し／
    /// 満干潮時刻なし）のヒットは「範囲外」ではなく材料なしのため数えない。
    /// pond の釣行のヒットも対象外（分布本体と同じ）。
    public static func turningPointOutOfRangeCount(
        trips: [Trip], hits: [Hit], pondFieldIDs: Set<UUID> = []
    ) -> Int {
        let tripByID = tripLookup(trips)
        var count = 0
        for hit in CatchStats.validHits(hits) {
            guard let trip = tripByID[hit.tripID],
                  !isPondTrip(trip, pondFieldIDs: pondFieldIDs) else { continue }
            let events = snapshotEvents(of: trip)
            guard let nearest = events.min(by: {
                abs($0.time.timeIntervalSince(hit.caughtAt))
                    < abs($1.time.timeIntervalSince(hit.caughtAt))
            }) else { continue }
            let offsetMinutes = hit.caughtAt.timeIntervalSince(nearest.time) / 60
            let bucketIndex = Int(((offsetMinutes + 30) / 60).rounded(.down))
            if !turningPointOffsetRange.contains(bucketIndex) { count += 1 }
        }
        return count
    }

    // MARK: - 潮×時間帯クロス集計

    /// ヒット時刻時点の潮の動き。
    public enum TidePhase: String, Codable, Sendable, Equatable, CaseIterable {
        /// 上げ（干潮→満潮の間）。
        case rising
        /// 下げ（満潮→干潮の間）。
        case falling
        /// 判定不能（イベント不足・スナップショット範囲外）。
        case unknown
    }

    /// 潮の動き別の時間帯（0〜23時）ヒット数。
    public struct TidePhaseHours: Equatable {
        public var phase: TidePhase
        /// 24件（0時〜23時）のヒット数。
        public var hourlyCounts: [Int]

        public init(phase: TidePhase, hourlyCounts: [Int]) {
            self.phase = phase
            self.hourlyCounts = hourlyCounts
        }
    }

    /// ヒット時刻の潮の動きを、所属釣行のスナップショットの満干潮時刻から判定する。
    ///
    /// ヒットを挟む前後のイベントが両方そろう場合だけ判定する:
    /// 前が干潮・次が満潮なら上げ、前が満潮・次が干潮なら下げ。
    /// 最初のイベントより前・最後のイベントより後（日跨ぎ釣行の翌日分を含む）は
    /// スナップショットに材料が無いため判定不能とする。
    public static func tidePhase(at date: Date, trip: Trip) -> TidePhase {
        let events = snapshotEvents(of: trip)
        guard events.count >= 2 else { return .unknown }
        var previous: (time: Date, kind: TideEventKind)?
        var next: (time: Date, kind: TideEventKind)?
        for event in events {
            if event.time <= date { previous = event }
            if event.time >= date, next == nil { next = event }
        }
        guard let previous, let next, previous.time != next.time else { return .unknown }
        switch (previous.kind, next.kind) {
        case (.low, .high): return .rising
        case (.high, .low): return .falling
        default: return .unknown
        }
    }

    /// 潮×時間帯クロス集計。
    ///
    /// 潮の動き（上げ／下げ／判定不能）× 時間帯（Hit の TZ 基準 0〜23時）の
    /// ヒット数マトリクス。pond の釣行のヒットは除外する。
    /// スナップショットが無い釣行のヒットは「判定不能」に入る
    /// （潮分析の対象外として黙って消すのではなく、判定不能として明示する）。
    /// 戻り値は常に 3 件（上げ／下げ／判定不能の順）。
    public static func tidePhaseHourlyMatrix(
        trips: [Trip], hits: [Hit], pondFieldIDs: Set<UUID> = []
    ) -> [TidePhaseHours] {
        let tripByID = tripLookup(trips)
        var matrix: [TidePhase: [Int]] = [
            .rising: [Int](repeating: 0, count: 24),
            .falling: [Int](repeating: 0, count: 24),
            .unknown: [Int](repeating: 0, count: 24),
        ]
        for hit in CatchStats.validHits(hits) {
            guard let trip = tripByID[hit.tripID],
                  !isPondTrip(trip, pondFieldIDs: pondFieldIDs) else { continue }
            let phase = tidePhase(at: hit.caughtAt, trip: trip)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: hit.timeZoneID) ?? .current
            let hour = calendar.component(.hour, from: hit.caughtAt)
            if (0..<24).contains(hour) {
                matrix[phase]?[hour] += 1
            }
        }
        return TidePhase.allCases.map {
            TidePhaseHours(phase: $0, hourlyCounts: matrix[$0] ?? [Int](repeating: 0, count: 24))
        }
    }

    // MARK: - 実績カレンダー

    /// 日別の釣行数と総匹数（実績カレンダーのグリッド表示用）。
    public struct DayTotal: Equatable {
        public var year: Int
        public var month: Int
        public var day: Int
        /// その日の釣行数（ゼロ釣行を含む）。
        public var tripCount: Int
        /// その日の総匹数（その日の釣行に属する有効 Hit）。
        public var totalCount: Int

        public init(year: Int, month: Int, day: Int, tripCount: Int, totalCount: Int) {
            self.year = year
            self.month = month
            self.day = day
            self.tripCount = tripCount
            self.totalCount = totalCount
        }
    }

    /// 日別集計。日は「釣行の開始日」を、その釣行のタイムゾーンで判定する
    /// （日跨ぎ釣行のヒットも開始日の釣行に数える。月別集計と同じ意味論）。
    /// 並びは年月日昇順。釣行の無い日は含まない（グリッドの空白は表示側の責務）。
    public static func dailyCalendar(trips: [Trip], hits: [Hit]) -> [DayTotal] {
        let counts = countByTrip(trips: trips, hits: hits)
        var buckets: [String: DayTotal] = [:]
        for trip in trips {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: trip.timeZoneID) ?? .current
            let comps = calendar.dateComponents([.year, .month, .day], from: trip.startedAt)
            guard let year = comps.year, let month = comps.month, let day = comps.day else {
                continue
            }
            let key = "\(year)-\(month)-\(day)"
            var bucket = buckets[key] ?? DayTotal(
                year: year, month: month, day: day, tripCount: 0, totalCount: 0)
            bucket.tripCount += 1
            bucket.totalCount += counts[trip.id] ?? 0
            buckets[key] = bucket
        }
        return buckets.values.sorted { lhs, rhs in
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            if lhs.month != rhs.month { return lhs.month < rhs.month }
            return lhs.day < rhs.day
        }
    }

    // MARK: - 類似条件デイ・リファレンス

    /// 類似条件の過去釣行1件分の事実データ（日付・条件・匹数）。
    /// 「おすすめ」ではなく事実の列挙に徹するため、評価値やスコアは持たない。
    public struct SimilarTripFact: Equatable {
        public var tripID: UUID
        /// 開始時刻（絶対時刻。表示は釣行の TZ 基準で行う）。
        public var startedAt: Date
        public var timeZoneID: String
        public var kind: TripKind
        /// 潮まわり名（スナップショットが無い釣行は nil）。
        public var tideName: String?
        /// その釣行の総匹数（有効 Hit）。
        public var totalCount: Int

        public init(
            tripID: UUID, startedAt: Date, timeZoneID: String,
            kind: TripKind, tideName: String?, totalCount: Int
        ) {
            self.tripID = tripID
            self.startedAt = startedAt
            self.timeZoneID = timeZoneID
            self.kind = kind
            self.tideName = tideName
            self.totalCount = totalCount
        }
    }

    /// 類似条件デイ・リファレンス。
    ///
    /// 基準の釣行と同じ条件の釣行を列挙する。条件は:
    /// - 種別（kind）が同じ
    /// - 基準の釣行に潮まわり名がある場合は、潮まわり名も同じ
    ///   （基準に潮まわり名が無い場合は種別のみで照合する）
    /// 基準の釣行自身は含まない。並びは開始が新しい順。
    /// pond の釣行は他の潮系集計と同様に除外する（小-7 対応:
    /// 種別が pond でなくても、フィールド種別が pond の釣行は含めない）。
    public static func similarTrips(
        reference: Trip, trips: [Trip], hits: [Hit], pondFieldIDs: Set<UUID> = []
    ) -> [SimilarTripFact] {
        let counts = countByTrip(trips: trips, hits: hits)
        let referenceTideName = reference.tideSnapshot?.tideName
        return trips
            .filter { trip in
                guard trip.id != reference.id, trip.kind == reference.kind else { return false }
                guard !isPondTrip(trip, pondFieldIDs: pondFieldIDs) else { return false }
                if let referenceTideName, !referenceTideName.isEmpty {
                    return trip.tideSnapshot?.tideName == referenceTideName
                }
                return true
            }
            .map { trip in
                SimilarTripFact(
                    tripID: trip.id,
                    startedAt: trip.startedAt,
                    timeZoneID: trip.timeZoneID,
                    kind: trip.kind,
                    tideName: trip.tideSnapshot?.tideName,
                    totalCount: counts[trip.id] ?? 0
                )
            }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                return lhs.tripID.uuidString < rhs.tripID.uuidString
            }
    }

    // MARK: - 場所別

    /// 場所別の釣行数・総匹数・1回平均。
    public struct PlaceTotal: Equatable {
        /// 場所 ID。未設定の釣行は nil（「場所未設定」の1区分）。
        public var placeID: UUID?
        public var tripCount: Int
        public var totalCount: Int
        public var averagePerTrip: Double

        public init(placeID: UUID?, tripCount: Int, totalCount: Int, averagePerTrip: Double) {
            self.placeID = placeID
            self.tripCount = tripCount
            self.totalCount = totalCount
            self.averagePerTrip = averagePerTrip
        }
    }

    /// 場所別集計（ドリルダウンの入力）。名前解決は呼び出し側の責務。
    /// 並びは要件 S7④「場所別1回平均ランキング」に合わせ、1回平均の高い順
    /// （中-1 対応。同点時は総匹数の多い順→釣行数の多い順→未設定は同条件で
    /// 最後→placeID 文字列順で決定的にする）。
    public static func placeBreakdown(trips: [Trip], hits: [Hit]) -> [PlaceTotal] {
        let counts = countByTrip(trips: trips, hits: hits)
        var buckets: [UUID?: (trips: Int, total: Int)] = [:]
        for trip in trips {
            var bucket = buckets[trip.placeID] ?? (trips: 0, total: 0)
            bucket.trips += 1
            bucket.total += counts[trip.id] ?? 0
            buckets[trip.placeID] = bucket
        }
        return buckets
            .map { PlaceTotal(
                placeID: $0.key,
                tripCount: $0.value.trips,
                totalCount: $0.value.total,
                averagePerTrip: $0.value.trips > 0
                    ? Double($0.value.total) / Double($0.value.trips) : 0
            ) }
            .sorted { lhs, rhs in
                if lhs.averagePerTrip != rhs.averagePerTrip {
                    return lhs.averagePerTrip > rhs.averagePerTrip
                }
                if lhs.totalCount != rhs.totalCount { return lhs.totalCount > rhs.totalCount }
                if lhs.tripCount != rhs.tripCount { return lhs.tripCount > rhs.tripCount }
                // 未設定（nil）は同条件なら最後に置く。
                if (lhs.placeID == nil) != (rhs.placeID == nil) { return rhs.placeID == nil }
                return (lhs.placeID?.uuidString ?? "") < (rhs.placeID?.uuidString ?? "")
            }
    }

    // MARK: - サイズベスト記録

    /// 魚種別のサイズベスト（最大サイズのヒット1件）。
    public struct SpeciesSizeBest: Equatable {
        public var speciesID: UUID
        /// 最大サイズ（cm。内部保存は常に cm）。
        public var sizeCm: Double
        /// そのヒットの時刻。
        public var caughtAt: Date
        /// そのヒットの所属釣行 ID。
        public var tripID: UUID

        public init(speciesID: UUID, sizeCm: Double, caughtAt: Date, tripID: UUID) {
            self.speciesID = speciesID
            self.sizeCm = sizeCm
            self.caughtAt = caughtAt
            self.tripID = tripID
        }
    }

    /// 魚種別サイズベスト記録。サイズ未記録（sizeCm が nil）のヒットは対象外。
    /// 同サイズの場合は早い時刻の方を採る。並びはサイズの大きい順
    /// （同サイズは speciesID で安定させる）。
    public static func sizeBests(hits: [Hit]) -> [SpeciesSizeBest] {
        var best: [UUID: SpeciesSizeBest] = [:]
        for hit in CatchStats.validHits(hits) {
            guard let size = hit.sizeCm else { continue }
            let candidate = SpeciesSizeBest(
                speciesID: hit.speciesID, sizeCm: size,
                caughtAt: hit.caughtAt, tripID: hit.tripID)
            if let current = best[hit.speciesID] {
                if size > current.sizeCm
                    || (size == current.sizeCm && hit.caughtAt < current.caughtAt) {
                    best[hit.speciesID] = candidate
                }
            } else {
                best[hit.speciesID] = candidate
            }
        }
        return best.values.sorted { lhs, rhs in
            if lhs.sizeCm != rhs.sizeCm { return lhs.sizeCm > rhs.sizeCm }
            return lhs.speciesID.uuidString < rhs.speciesID.uuidString
        }
    }
}

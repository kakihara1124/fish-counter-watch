import Foundation

/// 分析タブ（iPhone）向けの基本集計。純粋関数群（UI は表示に徹する）。
///
/// 対象範囲（フェーズA）: KPI（釣行数／総匹数／1回平均／自己ベスト）、
/// 魚種別（累計・構成比）、月別推移、時間帯別。潮まわり別・クロス集計などの
/// 条件分析はフェーズBで追加する。
///
/// 集計の原則:
/// - 対象は「論理削除されていない Hit」だけ（`CatchStats` と同じ意味論）
/// - ゼロ釣行（ヒット0件の釣行）も釣行数に数える（分析の母数を正しく保つため）
/// - 日付の区切りは各レコードが保持するタイムゾーン基準（§2.8。
///   現在地 TZ で再解釈しない）
/// - 予測・断定はしない。ここが返すのは事実の集計値だけ
public enum TripAnalytics {

    // MARK: - KPI

    /// 分析の頭に置く基礎指標。
    public struct Summary: Equatable {
        /// 釣行数（ゼロ釣行を含む。渡された Trip の件数）。
        public var tripCount: Int
        /// 総匹数（対象 Trip に属する有効 Hit の総数。リリース込み）。
        public var totalCount: Int
        /// 1釣行あたり平均（総匹数 ÷ 釣行数）。釣行がなければ 0。
        public var averagePerTrip: Double
        /// 自己ベスト（1釣行の最大匹数）。釣行がなければ 0。
        public var bestTripCount: Int
        /// 自己ベストの釣行 ID。同数の場合は開始が早い方。釣行がなければ nil。
        public var bestTripID: UUID?

        public init(
            tripCount: Int,
            totalCount: Int,
            averagePerTrip: Double,
            bestTripCount: Int,
            bestTripID: UUID?
        ) {
            self.tripCount = tripCount
            self.totalCount = totalCount
            self.averagePerTrip = averagePerTrip
            self.bestTripCount = bestTripCount
            self.bestTripID = bestTripID
        }
    }

    /// KPI 集計。
    /// - Parameters:
    ///   - trips: 対象の釣行（呼び出し側で論理削除済みを除いて渡すこと）
    ///   - hits: 有効 Hit の候補（論理削除済みは内部で除外する。
    ///     対象 Trip に属さない Hit は数えない）
    public static func summary(trips: [Trip], hits: [Hit]) -> Summary {
        let tripIDs = Set(trips.map(\.id))
        var countByTrip: [UUID: Int] = [:]
        for hit in CatchStats.validHits(hits) where tripIDs.contains(hit.tripID) {
            countByTrip[hit.tripID, default: 0] += 1
        }
        let total = countByTrip.values.reduce(0, +)
        let best = trips
            .map { (id: $0.id, count: countByTrip[$0.id] ?? 0, startedAt: $0.startedAt) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .first
        return Summary(
            tripCount: trips.count,
            totalCount: total,
            averagePerTrip: trips.isEmpty ? 0 : Double(total) / Double(trips.count),
            bestTripCount: best?.count ?? 0,
            bestTripID: best?.id
        )
    }

    // MARK: - 魚種別

    /// 魚種別の累計（構成比つき）。
    public struct SpeciesTotal: Equatable {
        public var speciesID: UUID
        /// 累計匹数（リリース込み）。
        public var count: Int
        /// キープ数（リリースを除いた数）。
        public var keptCount: Int
        /// 構成比（0...1）。総数が 0 のときは 0。
        public var share: Double

        public init(speciesID: UUID, count: Int, keptCount: Int, share: Double) {
            self.speciesID = speciesID
            self.count = count
            self.keptCount = keptCount
            self.share = share
        }
    }

    /// 魚種別集計。並びは匹数の多い順（同数は speciesID で安定させる）。
    /// 名前解決は呼び出し側（リポジトリ）の責務。
    public static func speciesBreakdown(hits: [Hit]) -> [SpeciesTotal] {
        let valid = CatchStats.validHits(hits)
        let total = valid.count
        var counts: [UUID: (count: Int, kept: Int)] = [:]
        for hit in valid {
            var entry = counts[hit.speciesID] ?? (count: 0, kept: 0)
            entry.count += 1
            if hit.isKept { entry.kept += 1 }
            counts[hit.speciesID] = entry
        }
        return counts
            .map { SpeciesTotal(
                speciesID: $0.key,
                count: $0.value.count,
                keptCount: $0.value.kept,
                share: total > 0 ? Double($0.value.count) / Double(total) : 0
            ) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.speciesID.uuidString < rhs.speciesID.uuidString
            }
    }

    // MARK: - 月別

    /// 月別の釣行数と総匹数。
    public struct MonthTotal: Equatable {
        public var year: Int
        public var month: Int
        /// その月の釣行数（ゼロ釣行を含む）。
        public var tripCount: Int
        /// その月の総匹数（その月の釣行に属する有効 Hit）。
        public var totalCount: Int

        public init(year: Int, month: Int, tripCount: Int, totalCount: Int) {
            self.year = year
            self.month = month
            self.tripCount = tripCount
            self.totalCount = totalCount
        }
    }

    /// 月別集計。月は「釣行の開始日」を、その釣行のタイムゾーンで判定する。
    /// ヒットは所属する釣行の月に数える。並びは年月昇順。
    public static func monthly(trips: [Trip], hits: [Hit]) -> [MonthTotal] {
        var countByTrip: [UUID: Int] = [:]
        for hit in CatchStats.validHits(hits) {
            countByTrip[hit.tripID, default: 0] += 1
        }
        var buckets: [String: MonthTotal] = [:]
        for trip in trips {
            let comps = yearMonth(of: trip.startedAt, timeZoneID: trip.timeZoneID)
            let key = "\(comps.year)-\(comps.month)"
            var bucket = buckets[key] ?? MonthTotal(
                year: comps.year, month: comps.month, tripCount: 0, totalCount: 0
            )
            bucket.tripCount += 1
            bucket.totalCount += countByTrip[trip.id] ?? 0
            buckets[key] = bucket
        }
        return buckets.values.sorted { lhs, rhs in
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            return lhs.month < rhs.month
        }
    }

    // MARK: - 時間帯別

    /// 時間帯別（0〜23時）のヒット数。
    public struct HourTotal: Equatable {
        public var hour: Int
        public var count: Int

        public init(hour: Int, count: Int) {
            self.hour = hour
            self.count = count
        }
    }

    /// 時間帯別集計。時刻は各 Hit のタイムゾーンで判定する。
    /// 戻り値は常に 24 件（0時〜23時。記録のない時間帯は 0）。
    public static func hourly(hits: [Hit]) -> [HourTotal] {
        var counts = [Int](repeating: 0, count: 24)
        for hit in CatchStats.validHits(hits) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: hit.timeZoneID) ?? .current
            let hour = calendar.component(.hour, from: hit.caughtAt)
            if (0..<24).contains(hour) {
                counts[hour] += 1
            }
        }
        return (0..<24).map { HourTotal(hour: $0, count: counts[$0]) }
    }

    // MARK: - 内部

    private static func yearMonth(of date: Date, timeZoneID: String) -> (year: Int, month: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        let comps = calendar.dateComponents([.year, .month], from: date)
        return (comps.year ?? 0, comps.month ?? 0)
    }
}

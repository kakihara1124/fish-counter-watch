import Foundation

/// 釣行内の時間軸の分析（プロ分析の追加分。フェーズB-2 拡張）。純粋関数群。
///
/// 対象: ラッシュ区間・沈黙時間（最長無ヒット区間）、ペースメーター
/// （開始からの経過時間に対するヒットの推移）。
///
/// 定義（tech-design-v1.md §4.7 で固定。ここが唯一の実装）:
/// - ラッシュ区間: 隣り合うヒットの間隔が `rushGapThreshold`（15分）以下で
///   続いた最大のヒット列のうち、ヒット数が `rushMinimumHits`（3匹）以上のもの。
///   区間は [先頭ヒット時刻, 末尾ヒット時刻]、長さはその差。
/// - 沈黙: 釣行ウィンドウ [開始時刻, 終了時刻] の中でヒットの無い区間のうち
///   最長のもの。区間の候補は「開始→初ヒット」「ヒット間」「末ヒット→終了」。
///   ヒットが0件の釣行では沈黙を定義しない（nil）。進行中釣行はウィンドウ
///   終了を最終ヒット時刻とし、まだ続いている末尾の沈黙は数えない。
///   ウィンドウ外のヒット（開始前・終了後の事後追加）はウィンドウの端に
///   丸めて扱い、沈黙がウィンドウの外へ伸びることはない。
/// - ペース: 開始時刻を起点とする経過1時間の半開区間バケット
///   [開始+k時間, 開始+(k+1)時間) ごとのヒット数と累積数。
///   0匹のバケットも含めて返す（リズムの提示が目的なので間を落とさない）。
///   ウィンドウ終了後に記録されたヒット（事後追加）も黙って落とさず、
///   そのヒットを含むバケットまで拡張する。
///
/// 集計の原則（`TripAnalytics` / `TideAnalytics` と共通）:
/// - 対象は「論理削除されていない、その釣行に属する Hit」だけ
/// - 予測・断定・おすすめはしない。ここが返すのは事実の集計値だけ
public enum TripRhythmAnalytics {

    // MARK: - 定義（閾値）

    /// ラッシュとみなす隣接ヒット間隔の上限（秒）。ちょうどこの値も含む。
    public static let rushGapThreshold: TimeInterval = 15 * 60
    /// ラッシュとみなす最小ヒット数。
    public static let rushMinimumHits = 3

    // MARK: - 釣行単位のリズム

    /// ラッシュ区間1件。
    public struct RushInterval: Equatable {
        public var tripID: UUID
        /// 先頭ヒットの時刻。
        public var startedAt: Date
        /// 末尾ヒットの時刻。
        public var endedAt: Date
        public var hitCount: Int
        /// 区間の長さ（末尾 − 先頭）。
        public var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }

        public init(tripID: UUID, startedAt: Date, endedAt: Date, hitCount: Int) {
            self.tripID = tripID
            self.startedAt = startedAt
            self.endedAt = endedAt
            self.hitCount = hitCount
        }
    }

    /// 無ヒット区間1件。
    public struct SilenceSpan: Equatable {
        public var startedAt: Date
        public var endedAt: Date
        public var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }

        public init(startedAt: Date, endedAt: Date) {
            self.startedAt = startedAt
            self.endedAt = endedAt
        }
    }

    /// 1釣行分のリズム（ラッシュ区間列と最長沈黙）。
    public struct TripRhythm: Equatable {
        public var tripID: UUID
        /// 開始が早い順。
        public var rushes: [RushInterval]
        /// ヒットが0件の釣行では nil（沈黙を定義しない）。
        public var longestSilence: SilenceSpan?

        public init(tripID: UUID, rushes: [RushInterval], longestSilence: SilenceSpan?) {
            self.tripID = tripID
            self.rushes = rushes
            self.longestSilence = longestSilence
        }
    }

    /// 釣行ウィンドウの終了時刻。
    /// 終了済みは endedAt、進行中は最終ヒット時刻（ヒットが無ければ開始時刻）。
    /// endedAt が開始より前という異常値は開始時刻に丸める。
    private static func windowEnd(trip: Trip, hitTimes: [Date]) -> Date {
        if let endedAt = trip.endedAt {
            return max(endedAt, trip.startedAt)
        }
        return hitTimes.max() ?? trip.startedAt
    }

    /// 対象釣行の有効ヒット時刻（昇順。同点は ID で安定させる）。
    private static func sortedHitTimes(trip: Trip, hits: [Hit]) -> [Date] {
        CatchStats.validHits(hits)
            .filter { $0.tripID == trip.id }
            .sorted { lhs, rhs in
                if lhs.caughtAt != rhs.caughtAt { return lhs.caughtAt < rhs.caughtAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .map(\.caughtAt)
    }

    /// 全ヒットを釣行 ID ごとに1回で振り分けた時刻列（昇順）。
    /// 釣行横断の集計は釣行ごとに全件走査せず、この辞書を引く
    /// （既存集計の countByTrip と同じ1回走査方式。レビュー中-4 対応）。
    private static func hitTimesByTrip(_ hits: [Hit]) -> [UUID: [Date]] {
        var grouped: [UUID: [Hit]] = [:]
        for hit in CatchStats.validHits(hits) {
            grouped[hit.tripID, default: []].append(hit)
        }
        return grouped.mapValues { list in
            list.sorted { lhs, rhs in
                if lhs.caughtAt != rhs.caughtAt { return lhs.caughtAt < rhs.caughtAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .map(\.caughtAt)
        }
    }

    /// 1釣行のリズムを計算する。
    public static func rhythm(trip: Trip, hits: [Hit]) -> TripRhythm {
        let times = sortedHitTimes(trip: trip, hits: hits)
        return TripRhythm(
            tripID: trip.id,
            rushes: rushIntervals(tripID: trip.id, times: times),
            longestSilence: longestSilence(trip: trip, times: times)
        )
    }

    /// ヒット時刻列からラッシュ区間を抽出する（最大ラン方式）。
    private static func rushIntervals(tripID: UUID, times: [Date]) -> [RushInterval] {
        guard !times.isEmpty else { return [] }
        var result: [RushInterval] = []
        var runStart = 0
        func closeRun(endIndex: Int) {
            let count = endIndex - runStart + 1
            if count >= rushMinimumHits {
                result.append(RushInterval(
                    tripID: tripID,
                    startedAt: times[runStart],
                    endedAt: times[endIndex],
                    hitCount: count
                ))
            }
        }
        for index in 1..<times.count {
            let gap = times[index].timeIntervalSince(times[index - 1])
            if gap > rushGapThreshold {
                closeRun(endIndex: index - 1)
                runStart = index
            }
        }
        closeRun(endIndex: times.count - 1)
        return result
    }

    /// 最長の無ヒット区間。同点の場合は最も早い区間を返す。
    /// 沈黙は釣行ウィンドウ [開始, 終了] の内側だけで定義するため、
    /// ウィンドウ外のヒット（開始前・終了後の事後追加）はウィンドウの端に
    /// 丸めてから区間候補を作る（沈黙がウィンドウの外へ伸びることはない。
    /// レビュー重大-1 対応）。丸めは単調なので時刻順は保たれる。
    private static func longestSilence(trip: Trip, times: [Date]) -> SilenceSpan? {
        guard !times.isEmpty else { return nil }
        let end = windowEnd(trip: trip, hitTimes: times)
        let clamped = times.map { min(max($0, trip.startedAt), end) }
        let points = [trip.startedAt] + clamped + [end]
        var best: SilenceSpan?
        for index in 1..<points.count {
            let span = SilenceSpan(
                startedAt: points[index - 1],
                endedAt: max(points[index], points[index - 1]))
            if let current = best {
                if span.duration > current.duration { best = span }
            } else {
                best = span
            }
        }
        return best
    }

    // MARK: - 分布（釣行横断）

    /// 長さの分布バケット。区間は [lowerBound, upperBound) の半開区間
    /// （upperBound が nil は上限なし）。
    public struct DurationBucket: Equatable {
        public var lowerBound: TimeInterval
        public var upperBound: TimeInterval?
        public var count: Int

        public init(lowerBound: TimeInterval, upperBound: TimeInterval?, count: Int) {
            self.lowerBound = lowerBound
            self.upperBound = upperBound
            self.count = count
        }
    }

    /// ラッシュ区間の長さ分布の境界（秒）: 10分未満／10〜20分／20〜30分／30分以上。
    public static let rushDurationBucketEdges: [TimeInterval] = [0, 600, 1200, 1800]
    /// 最長沈黙の分布の境界（秒）: 30分未満／30分〜1時間／1〜2時間／2時間以上。
    public static let silenceBucketEdges: [TimeInterval] = [0, 1800, 3600, 7200]

    private static func bucketize(
        durations: [TimeInterval], edges: [TimeInterval]
    ) -> [DurationBucket] {
        var counts = [Int](repeating: 0, count: edges.count)
        for duration in durations {
            // 長さは定義上 0 以上。防御として負値は最小バケットに丸める
            // （異常値を最大区分へ黙って混ぜない。レビュー小-5 対応）。
            let value = max(0, duration)
            var index = edges.count - 1
            for candidate in 0..<edges.count {
                let upper = candidate + 1 < edges.count ? edges[candidate + 1] : nil
                if value >= edges[candidate], upper == nil || value < upper! {
                    index = candidate
                    break
                }
            }
            counts[index] += 1
        }
        return edges.enumerated().map { offset, lower in
            DurationBucket(
                lowerBound: lower,
                upperBound: offset + 1 < edges.count ? edges[offset + 1] : nil,
                count: counts[offset]
            )
        }
    }

    /// 全釣行のラッシュ区間の長さ分布。戻り値は常に境界の数（4件）。
    public static func rushDurationDistribution(trips: [Trip], hits: [Hit]) -> [DurationBucket] {
        let timesByTrip = hitTimesByTrip(hits)
        let durations = trips.flatMap { trip in
            rushIntervals(
                tripID: trip.id,
                times: timesByTrip[trip.id] ?? []
            ).map(\.duration)
        }
        return bucketize(durations: durations, edges: rushDurationBucketEdges)
    }

    /// 釣行ごとの最長沈黙の分布。ヒット0件の釣行（沈黙が定義できない）は
    /// 含めない。戻り値は常に境界の数（4件）。
    public static func longestSilenceDistribution(trips: [Trip], hits: [Hit]) -> [DurationBucket] {
        let timesByTrip = hitTimesByTrip(hits)
        let durations = trips.compactMap { trip in
            longestSilence(trip: trip, times: timesByTrip[trip.id] ?? [])?.duration
        }
        return bucketize(durations: durations, edges: silenceBucketEdges)
    }

    // MARK: - ペース（経過時間バケット）

    /// 経過1時間バケット1件分のペース。
    public struct HourPace: Equatable {
        /// 開始からの経過時間バケット（0 = 開始1時間目）。
        public var elapsedHour: Int
        /// そのバケット内のヒット数。
        public var count: Int
        /// そのバケット終了時点までの累積ヒット数。
        public var cumulativeCount: Int

        public init(elapsedHour: Int, count: Int, cumulativeCount: Int) {
            self.elapsedHour = elapsedHour
            self.count = count
            self.cumulativeCount = cumulativeCount
        }
    }

    /// ヒット時刻が属する経過バケット（開始前は 0 に丸める）。
    private static func bucketIndex(of date: Date, startedAt: Date) -> Int {
        let elapsed = date.timeIntervalSince(startedAt)
        guard elapsed > 0 else { return 0 }
        return Int((elapsed / 3600).rounded(.down))
    }

    /// バケット列の末尾インデックス。
    /// ウィンドウ終了時刻が属するバケット（終了がちょうど◯時間の境界に
    /// ある場合は、その境界は次のバケットの開始点なので前のバケット）と、
    /// 最終ヒットのバケットの大きい方。終了時刻は小数秒を持ちうるため、
    /// 「1秒引く」ような整数秒前提の丸めはしない（レビュー中-1 対応:
    /// 3600.5秒の釣行や1秒未満の釣行でも末尾がずれたり負になったりしない）。
    private static func lastBucketIndex(trip: Trip, times: [Date]) -> Int {
        let end = windowEnd(trip: trip, hitTimes: times)
        let duration = end.timeIntervalSince(trip.startedAt)
        var last = 0
        if duration > 0 {
            let fullHours = duration / 3600
            last = Int(fullHours.rounded(.down))
            if fullHours == Double(last) {
                // ちょうど◯時間で終わる場合は前のバケットが末尾。
                last -= 1
            }
            last = max(last, 0)
        }
        if let lastHit = times.max() {
            last = max(last, bucketIndex(of: lastHit, startedAt: trip.startedAt))
        }
        return last
    }

    /// 1釣行のペース。バケットは 0 から末尾まで欠けなく返す
    /// （0匹のバケットも含む）。
    public static func hourlyPace(trip: Trip, hits: [Hit]) -> [HourPace] {
        pace(trip: trip, times: sortedHitTimes(trip: trip, hits: hits))
    }

    /// ヒット時刻列が確定している場合のペース計算（横断集計との共用部）。
    private static func pace(trip: Trip, times: [Date]) -> [HourPace] {
        let last = lastBucketIndex(trip: trip, times: times)
        var counts = [Int](repeating: 0, count: last + 1)
        for time in times {
            counts[bucketIndex(of: time, startedAt: trip.startedAt)] += 1
        }
        var cumulative = 0
        return counts.enumerated().map { offset, count in
            cumulative += count
            return HourPace(elapsedHour: offset, count: count, cumulativeCount: cumulative)
        }
    }

    /// 経過バケット1件分の釣行横断集計。
    public struct ElapsedHourTotal: Equatable {
        public var elapsedHour: Int
        /// そのバケットで釣れた全釣行の合計匹数。
        public var totalCount: Int
        /// そのバケットまで到達した釣行数（釣行ウィンドウがそのバケットに
        /// 届いた釣行。終了後に事後追加されたヒットがある場合は、その
        /// ヒットのバケットまで到達したものとして数える）。
        public var tripCount: Int

        public init(elapsedHour: Int, totalCount: Int, tripCount: Int) {
            self.elapsedHour = elapsedHour
            self.totalCount = totalCount
            self.tripCount = tripCount
        }
    }

    /// 釣行横断のペース集計。バケットは「いずれかの釣行が到達した範囲」まで。
    /// 釣行が無ければ空。
    public static func elapsedHourTotals(trips: [Trip], hits: [Hit]) -> [ElapsedHourTotal] {
        guard !trips.isEmpty else { return [] }
        let timesByTrip = hitTimesByTrip(hits)
        var totals: [Int: (total: Int, trips: Int)] = [:]
        var maxBucket = -1
        for trip in trips {
            let pace = pace(trip: trip, times: timesByTrip[trip.id] ?? [])
            guard let last = pace.last else { continue }
            maxBucket = max(maxBucket, last.elapsedHour)
            for bucket in pace {
                var entry = totals[bucket.elapsedHour] ?? (total: 0, trips: 0)
                entry.total += bucket.count
                entry.trips += 1
                totals[bucket.elapsedHour] = entry
            }
        }
        guard maxBucket >= 0 else { return [] }
        return (0...maxBucket).map { hour in
            let entry = totals[hour] ?? (total: 0, trips: 0)
            return ElapsedHourTotal(
                elapsedHour: hour, totalCount: entry.total, tripCount: entry.trips)
        }
    }
}

import XCTest
@testable import FishingCore

/// 釣行内リズム分析（TripRhythmAnalytics）のテスト。
///
/// 意味論の固定ポイント（定義は tech-design-v1.md §4.7）:
/// - ラッシュ区間 = 隣り合うヒットの間隔が15分以下で、3匹以上続いた最大ラン
/// - 沈黙 = 釣行ウィンドウ [開始, 終了] 内の無ヒット区間の最長（ヒット0件は nil）
/// - ペース = 開始からの経過1時間ごとのバケット（半開区間）。0匹のバケットも含む
/// - 対象は論理削除されていない、その釣行に属する Hit だけ
final class TripRhythmAnalyticsTests: XCTestCase {

    private let sawara = UUID()
    private let tai = UUID()

    private func makeDate(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0,
        timeZoneID: String = "Asia/Tokyo"
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID)!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        ))!
    }

    /// 2026-12-07 06:00 開始の釣行を作る。endedAt を渡せば終了済みにする。
    private func makeTrip(
        startedAt: Date, endedAt: Date? = nil, kind: TripKind = .boat
    ) -> Trip {
        let trip = Trip(startedAt: startedAt, timeZoneID: "Asia/Tokyo", kind: kind)
        if let endedAt {
            trip.endedAt = endedAt
            trip.state = .finished
        }
        return trip
    }

    private func makeHit(
        tripID: UUID, caughtAt: Date, deleted: Bool = false
    ) -> Hit {
        let hit = Hit(
            tripID: tripID, speciesID: sawara, caughtAt: caughtAt,
            timeZoneID: "Asia/Tokyo"
        )
        hit.isLogicallyDeleted = deleted
        return hit
    }

    /// 開始時刻 + 分オフセットのヒット列。
    private func hits(atOffsetsMinutes offsets: [Int], trip: Trip, from start: Date) -> [Hit] {
        offsets.map {
            makeHit(tripID: trip.id, caughtAt: start.addingTimeInterval(Double($0) * 60))
        }
    }

    /// 開始時刻 + 秒オフセットのヒット列（境界の秒精度ケース用）。
    private func hits(atOffsetsSeconds offsets: [Int], trip: Trip, from start: Date) -> [Hit] {
        offsets.map {
            makeHit(tripID: trip.id, caughtAt: start.addingTimeInterval(Double($0)))
        }
    }

    // MARK: - 空データ

    func testEmptyInputs() {
        let trip = makeTrip(
            startedAt: makeDate(2026, 12, 7, 6), endedAt: makeDate(2026, 12, 7, 12))
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: [])
        XCTAssertTrue(rhythm.rushes.isEmpty)
        XCTAssertNil(rhythm.longestSilence, "ヒット0件では沈黙は定義しない")

        let rushDist = TripRhythmAnalytics.rushDurationDistribution(trips: [], hits: [])
        XCTAssertEqual(rushDist.count, 4)
        XCTAssertTrue(rushDist.allSatisfy { $0.count == 0 })
        let silenceDist = TripRhythmAnalytics.longestSilenceDistribution(trips: [], hits: [])
        XCTAssertEqual(silenceDist.count, 4)
        XCTAssertTrue(silenceDist.allSatisfy { $0.count == 0 })

        XCTAssertTrue(TripRhythmAnalytics.elapsedHourTotals(trips: [], hits: []).isEmpty)
    }

    // MARK: - ラッシュ区間

    func testRushDetectedForThreeHitsWithinGapThreshold() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        // 06:00, 06:10, 06:20（間隔10分）→ ラッシュ1件・3匹・20分
        let hits = hits(atOffsetsMinutes: [0, 10, 20], trip: trip, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: hits)
        XCTAssertEqual(rhythm.rushes.count, 1)
        let rush = rhythm.rushes[0]
        XCTAssertEqual(rush.tripID, trip.id)
        XCTAssertEqual(rush.hitCount, 3)
        XCTAssertEqual(rush.startedAt, start)
        XCTAssertEqual(rush.endedAt, start.addingTimeInterval(20 * 60))
        XCTAssertEqual(rush.duration, 20 * 60, accuracy: 0.001)
    }

    func testRushGapExactlyAtThresholdCounts() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        // 間隔ちょうど15分は「15分以下」に含む
        let hits = hits(atOffsetsMinutes: [0, 15, 30], trip: trip, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: hits)
        XCTAssertEqual(rhythm.rushes.count, 1)
        XCTAssertEqual(rhythm.rushes[0].hitCount, 3)
    }

    func testRushBrokenByGapOverThreshold() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        // 0, 10, 31（間隔21分で分断）, 41, 51 → 後半の3匹だけがラッシュ
        let hits = hits(atOffsetsMinutes: [0, 10, 31, 41, 51], trip: trip, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: hits)
        XCTAssertEqual(rhythm.rushes.count, 1)
        XCTAssertEqual(rhythm.rushes[0].hitCount, 3)
        XCTAssertEqual(rhythm.rushes[0].startedAt, start.addingTimeInterval(31 * 60))
    }

    func testTwoHitsAreNotARush() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hits = hits(atOffsetsMinutes: [0, 5], trip: trip, from: start)
        XCTAssertTrue(TripRhythmAnalytics.rhythm(trip: trip, hits: hits).rushes.isEmpty)
    }

    func testMultipleRushesInOneTrip() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hits = hits(
            atOffsetsMinutes: [0, 5, 10, 120, 125, 130, 135], trip: trip, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: hits)
        XCTAssertEqual(rhythm.rushes.count, 2)
        XCTAssertEqual(rhythm.rushes[0].hitCount, 3)
        XCTAssertEqual(rhythm.rushes[1].hitCount, 4)
    }

    func testRushIgnoresDeletedAndOtherTripHits() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let other = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        var tripHits = hits(atOffsetsMinutes: [0, 5], trip: trip, from: start)
        tripHits.append(makeHit(
            tripID: trip.id, caughtAt: start.addingTimeInterval(10 * 60), deleted: true))
        tripHits += hits(atOffsetsMinutes: [0, 5, 10], trip: other, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: tripHits)
        XCTAssertTrue(rhythm.rushes.isEmpty, "削除済みと他釣行のヒットは数えない")
    }

    func testRushUnsortedInputIsSortedInternally() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hits = hits(atOffsetsMinutes: [20, 0, 10], trip: trip, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: hits)
        XCTAssertEqual(rhythm.rushes.count, 1)
        XCTAssertEqual(rhythm.rushes[0].startedAt, start)
    }

    func testRushGapOneSecondOverThresholdBreaks() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        // 間隔 901秒（15分+1秒）で分断され、どちらのランも3匹に届かない
        let hits = hits(atOffsetsSeconds: [0, 901, 1800], trip: trip, from: start)
        XCTAssertTrue(TripRhythmAnalytics.rhythm(trip: trip, hits: hits).rushes.isEmpty)
    }

    // MARK: - 沈黙（最長無ヒット区間）

    func testLongestSilencePicksMaxGapIncludingEdges() {
        let start = makeDate(2026, 12, 7, 6)
        let end = makeDate(2026, 12, 7, 12)
        let trip = makeTrip(startedAt: start, endedAt: end)
        // 区間: 開始→初 60分 / 間 10分 / 間 170分 / 末→終了 120分 → 最長は170分
        let hits = hits(atOffsetsMinutes: [60, 70, 240], trip: trip, from: start)
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        XCTAssertNotNil(silence)
        XCTAssertEqual(silence?.duration ?? 0, 170 * 60, accuracy: 0.001)
        XCTAssertEqual(silence?.startedAt, start.addingTimeInterval(70 * 60))
        XCTAssertEqual(silence?.endedAt, start.addingTimeInterval(240 * 60))
    }

    func testLongestSilenceTiePicksEarliest() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 10))
        // 区間: 60分 / 60分 / 60分 → 同点は最も早い区間
        let hits = hits(atOffsetsMinutes: [60, 120, 180], trip: trip, from: start)
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        XCTAssertEqual(silence?.startedAt, start)
        XCTAssertEqual(silence?.duration ?? 0, 60 * 60, accuracy: 0.001)
    }

    func testLongestSilenceSingleHit() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hits = hits(atOffsetsMinutes: [30], trip: trip, from: start)
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        // 前 30分 / 後 330分 → 後が最長
        XCTAssertEqual(silence?.duration ?? 0, 330 * 60, accuracy: 0.001)
        XCTAssertEqual(silence?.startedAt, start.addingTimeInterval(30 * 60))
        XCTAssertEqual(silence?.endedAt, makeDate(2026, 12, 7, 12))
    }

    func testLongestSilenceActiveTripEndsAtLastHit() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start)  // 進行中（endedAt なし）
        let hits = hits(atOffsetsMinutes: [30, 90], trip: trip, from: start)
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        // ウィンドウ終了 = 最終ヒット。区間: 30分 / 60分 / 末尾0分 → 60分
        XCTAssertEqual(silence?.duration ?? 0, 60 * 60, accuracy: 0.001)
        XCTAssertEqual(silence?.endedAt, start.addingTimeInterval(90 * 60))
    }

    func testLongestSilenceDoesNotExtendBeyondTripEnd() {
        // レビュー重大-1 の再現ケース: 終了後に事後追加されたヒットが
        // あっても、沈黙は釣行ウィンドウの内側で閉じる。
        let start = makeDate(2026, 12, 7, 6)
        let end = makeDate(2026, 12, 7, 7)
        let trip = makeTrip(startedAt: start, endedAt: end)
        let hits = [
            makeHit(tripID: trip.id, caughtAt: makeDate(2026, 12, 7, 6, 10)),
            makeHit(tripID: trip.id, caughtAt: makeDate(2026, 12, 7, 9, 30)),
        ]
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        XCTAssertEqual(silence?.duration ?? 0, 50 * 60, accuracy: 0.001)
        XCTAssertEqual(silence?.startedAt, makeDate(2026, 12, 7, 6, 10))
        XCTAssertEqual(silence?.endedAt, end)
    }

    func testLongestSilenceDoesNotStartBeforeTripStart() {
        // 開始前に記録されたヒットがあっても、沈黙は開始時刻から測る。
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        let hits = [
            makeHit(tripID: trip.id, caughtAt: makeDate(2026, 12, 7, 4, 0)),
            makeHit(tripID: trip.id, caughtAt: makeDate(2026, 12, 7, 6, 50)),
        ]
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        XCTAssertEqual(silence?.duration ?? 0, 50 * 60, accuracy: 0.001)
        XCTAssertEqual(silence?.startedAt, start)
    }

    func testLongestSilenceIgnoresDeletedHit() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 9))
        var hits = hits(atOffsetsMinutes: [30, 150], trip: trip, from: start)
        hits.append(makeHit(
            tripID: trip.id, caughtAt: start.addingTimeInterval(90 * 60), deleted: true))
        let silence = TripRhythmAnalytics.rhythm(trip: trip, hits: hits).longestSilence
        // 削除済みは区間を分断しない: 区間は 30分 / 120分 / 30分 → 120分
        XCTAssertEqual(silence?.duration ?? 0, 120 * 60, accuracy: 0.001)
    }

    func testEndedAtBeforeStartedAtIsClamped() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 5))
        let hits = hits(atOffsetsMinutes: [10], trip: trip, from: start)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: hits)
        // ウィンドウは [開始, 開始] に丸まり、沈黙は長さ0（負にはならない）
        XCTAssertEqual(rhythm.longestSilence?.duration ?? -1, 0, accuracy: 0.001)
        // ペースも落ちない（ヒットのバケット0だけ）
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.count, 1)
        XCTAssertEqual(pace[0].count, 1)
    }

    // MARK: - ラッシュ区間の長さ分布（釣行横断）

    func testRushDurationDistributionBuckets() {
        let start = makeDate(2026, 12, 7, 6)
        // 5分（3匹・間隔狭）のラッシュ
        let tripA = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hitsA = hits(atOffsetsMinutes: [0, 2, 5], trip: tripA, from: start)
        // 25分（4匹）のラッシュ
        let tripB = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hitsB = hits(atOffsetsMinutes: [0, 8, 16, 25], trip: tripB, from: start)
        // ちょうど10分（境界は上のバケットに入る）
        let tripC = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hitsC = hits(atOffsetsMinutes: [0, 5, 10], trip: tripC, from: start)
        let dist = TripRhythmAnalytics.rushDurationDistribution(
            trips: [tripA, tripB, tripC], hits: hitsA + hitsB + hitsC)
        XCTAssertEqual(dist.count, 4)
        XCTAssertEqual(dist[0].count, 1, "10分未満: 5分")
        XCTAssertEqual(dist[1].count, 1, "10〜20分: ちょうど10分")
        XCTAssertEqual(dist[2].count, 1, "20〜30分: 25分")
        XCTAssertEqual(dist[3].count, 0, "30分以上: なし")
        XCTAssertEqual(dist[0].lowerBound, 0)
        XCTAssertEqual(dist[0].upperBound, 600)
        XCTAssertNil(dist[3].upperBound)
    }

    func testRushDurationDistributionUpperBoundaries() {
        let start = makeDate(2026, 12, 7, 6)
        // ちょうど20分 → 20〜30分のバケット
        let tripA = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hitsA = hits(atOffsetsMinutes: [0, 10, 20], trip: tripA, from: start)
        // ちょうど30分 → 30分以上のバケット
        let tripB = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let hitsB = hits(atOffsetsMinutes: [0, 15, 30], trip: tripB, from: start)
        let dist = TripRhythmAnalytics.rushDurationDistribution(
            trips: [tripA, tripB], hits: hitsA + hitsB)
        XCTAssertEqual(dist[2].count, 1, "ちょうど20分は20〜30分")
        XCTAssertEqual(dist[3].count, 1, "ちょうど30分は30分以上")
    }

    // MARK: - 最長沈黙の分布（釣行横断）

    func testLongestSilenceDistributionBuckets() {
        let start = makeDate(2026, 12, 7, 6)
        // 最長沈黙 20分（ヒットが密）
        let tripA = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        let hitsA = hits(atOffsetsMinutes: [10, 30, 50], trip: tripA, from: start)
        // 最長沈黙 90分（区間: 30分 / 90分 / 90分）
        let tripB = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 9, 30))
        let hitsB = hits(atOffsetsMinutes: [30, 120], trip: tripB, from: start)
        // ヒット0件 → 分布に含めない
        let tripC = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 12))
        let dist = TripRhythmAnalytics.longestSilenceDistribution(
            trips: [tripA, tripB, tripC], hits: hitsA + hitsB)
        XCTAssertEqual(dist.count, 4)
        XCTAssertEqual(dist[0].count, 1, "30分未満: 20分")
        XCTAssertEqual(dist[1].count, 0, "30分〜1時間")
        XCTAssertEqual(dist[2].count, 1, "1〜2時間: 90分")
        XCTAssertEqual(dist[3].count, 0, "2時間以上")
    }

    func testLongestSilenceDistributionBoundaries() {
        let start = makeDate(2026, 12, 7, 6)
        // ちょうど30分 → 30分〜1時間のバケット（区間: 15分 / 30分 / 15分）
        let tripA = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        let hitsA = hits(atOffsetsMinutes: [15, 45], trip: tripA, from: start)
        // ちょうど1時間 → 1〜2時間のバケット（区間: 30分 / 60分 / 30分）
        let tripB = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 8))
        let hitsB = hits(atOffsetsMinutes: [30, 90], trip: tripB, from: start)
        // ちょうど2時間 → 2時間以上のバケット（区間: 30分 / 120分 / 90分）
        let tripC = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 10))
        let hitsC = hits(atOffsetsMinutes: [30, 150], trip: tripC, from: start)
        let dist = TripRhythmAnalytics.longestSilenceDistribution(
            trips: [tripA, tripB, tripC], hits: hitsA + hitsB + hitsC)
        XCTAssertEqual(dist[0].count, 0)
        XCTAssertEqual(dist[1].count, 1, "ちょうど30分は30分〜1時間")
        XCTAssertEqual(dist[2].count, 1, "ちょうど1時間は1〜2時間")
        XCTAssertEqual(dist[3].count, 1, "ちょうど2時間は2時間以上")
    }

    // MARK: - ペース（釣行単位）

    func testHourlyPaceBucketsAndCumulative() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 9))
        // +30分, +42分, +2時間12分 → バケット [2, 0, 1]、累積 [2, 2, 3]
        let hits = hits(atOffsetsMinutes: [30, 42, 132], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.count, 3, "3時間の釣行はバケット3つ（0匹の時間も含む）")
        XCTAssertEqual(pace.map(\.elapsedHour), [0, 1, 2])
        XCTAssertEqual(pace.map(\.count), [2, 0, 1])
        XCTAssertEqual(pace.map(\.cumulativeCount), [2, 2, 3])
    }

    func testHourlyPaceExactHourEndDoesNotAddEmptyBucket() {
        let start = makeDate(2026, 12, 7, 6)
        // ちょうど1時間で終了 → バケットは開始1時間目だけ
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        let hits = hits(atOffsetsMinutes: [10], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.count, 1)
        XCTAssertEqual(pace[0].count, 1)
    }

    func testHourlyPaceHitExactlyOnHourBoundaryGoesToNextBucket() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 9))
        // +60分ちょうどは半開区間のため次のバケット
        let hits = hits(atOffsetsMinutes: [60], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.map(\.count), [0, 1, 0])
    }

    func testHourlyPaceExtendsToHitAfterTripEnd() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        // 事後追加で終了後に記録されたヒットも黙って落とさない
        let hits = hits(atOffsetsMinutes: [10, 150], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.count, 3)
        XCTAssertEqual(pace.map(\.count), [1, 0, 1])
    }

    func testHourlyPaceNoHitsReturnsZeroBucketsThroughWindow() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 8, 30))
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: [])
        XCTAssertEqual(pace.count, 3)
        XCTAssertTrue(pace.allSatisfy { $0.count == 0 && $0.cumulativeCount == 0 })
    }

    func testHourlyPaceFractionalSecondDuration() {
        // レビュー中-1: 終了時刻が小数秒を持つ場合も末尾バケットを落とさない。
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(
            startedAt: start, endedAt: start.addingTimeInterval(3600.5))
        let hits = hits(atOffsetsMinutes: [30], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.count, 2, "1時間+0.5秒の釣行はバケット2つ")
        XCTAssertEqual(pace.map(\.count), [1, 0])
    }

    func testHourlyPaceSubSecondTripDoesNotCrash() {
        // レビュー中-1: 1秒未満の釣行でも末尾バケットが負にならない。
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(
            startedAt: start, endedAt: start.addingTimeInterval(0.5))
        let hits = hits(atOffsetsSeconds: [0], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        XCTAssertEqual(pace.count, 1)
        XCTAssertEqual(pace[0].count, 1)
    }

    func testHourlyPaceActiveTrip() {
        let start = makeDate(2026, 12, 7, 6)
        let trip = makeTrip(startedAt: start)  // 進行中
        let hits = hits(atOffsetsMinutes: [30, 90], trip: trip, from: start)
        let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
        // ウィンドウ終了 = 最終ヒット（+90分）→ バケットは2つ
        XCTAssertEqual(pace.map(\.count), [1, 1])
        XCTAssertEqual(pace.map(\.cumulativeCount), [1, 2])
    }

    // MARK: - ペース（釣行横断）

    func testElapsedHourTotalsAcrossTrips() {
        let start = makeDate(2026, 12, 7, 6)
        // 釣行A: 3時間、ヒット +30分・+90分
        let tripA = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 9))
        let hitsA = hits(atOffsetsMinutes: [30, 90], trip: tripA, from: start)
        // 釣行B: 1時間、ヒット +10分
        let tripB = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        let hitsB = hits(atOffsetsMinutes: [10], trip: tripB, from: start)
        let totals = TripRhythmAnalytics.elapsedHourTotals(
            trips: [tripA, tripB], hits: hitsA + hitsB)
        XCTAssertEqual(totals.count, 3)
        XCTAssertEqual(totals[0].totalCount, 2)
        XCTAssertEqual(totals[0].tripCount, 2, "開始1時間目は両釣行とも到達")
        XCTAssertEqual(totals[1].totalCount, 1)
        XCTAssertEqual(totals[1].tripCount, 1, "開始2時間目に到達したのは釣行Aだけ")
        XCTAssertEqual(totals[2].totalCount, 0)
        XCTAssertEqual(totals[2].tripCount, 1)
    }

    func testElapsedHourTotalsWithHitAfterTripEnd() {
        let start = makeDate(2026, 12, 7, 6)
        // 1時間の釣行に、終了後（+150分）の事後追加ヒットがある
        let trip = makeTrip(startedAt: start, endedAt: makeDate(2026, 12, 7, 7))
        let hits = hits(atOffsetsMinutes: [10, 150], trip: trip, from: start)
        let totals = TripRhythmAnalytics.elapsedHourTotals(trips: [trip], hits: hits)
        XCTAssertEqual(totals.count, 3)
        XCTAssertEqual(totals.map(\.totalCount), [1, 0, 1])
        XCTAssertEqual(totals[2].tripCount, 1, "事後追加ヒットのバケットまで到達扱い")
    }
}

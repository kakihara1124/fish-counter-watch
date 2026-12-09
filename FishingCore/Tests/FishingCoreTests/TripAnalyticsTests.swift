import XCTest
@testable import FishingCore

/// 分析タブ向け基本集計（TripAnalytics）のテスト。
/// 意味論の固定ポイント: ゼロ釣行も母数に含む／論理削除は数えない／
/// 日付の区切りはレコード保持のタイムゾーン基準／予測ではなく事実の集計のみ。
final class TripAnalyticsTests: XCTestCase {

    private let sawara = UUID()
    private let tai = UUID()

    private func makeDate(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0,
        timeZoneID: String = "Asia/Tokyo"
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID)!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))!
    }

    private func makeTrip(startedAt: Date, timeZoneID: String = "Asia/Tokyo") -> Trip {
        Trip(startedAt: startedAt, timeZoneID: timeZoneID)
    }

    private func makeTimedHit(
        tripID: UUID, speciesID: UUID, caughtAt: Date,
        timeZoneID: String = "Asia/Tokyo", kept: Bool = true, deleted: Bool = false
    ) -> Hit {
        let hit = Hit(
            tripID: tripID, speciesID: speciesID, caughtAt: caughtAt,
            timeZoneID: timeZoneID, isKept: kept
        )
        hit.isLogicallyDeleted = deleted
        return hit
    }

    // MARK: - KPI（Summary）

    func testSummaryEmpty() {
        let summary = TripAnalytics.summary(trips: [], hits: [])
        XCTAssertEqual(summary.tripCount, 0)
        XCTAssertEqual(summary.totalCount, 0)
        XCTAssertEqual(summary.averagePerTrip, 0)
        XCTAssertEqual(summary.bestTripCount, 0)
        XCTAssertNil(summary.bestTripID)
    }

    func testSummaryIncludesZeroTripsInDenominator() {
        let tripA = makeTrip(startedAt: makeDate(2026, 12, 7, 6))
        let zeroTrip = makeTrip(startedAt: makeDate(2026, 12, 8, 6))
        let tripC = makeTrip(startedAt: makeDate(2026, 12, 9, 6))
        var hits: [Hit] = []
        for i in 0..<5 { hits.append(makeHit(tripID: tripA.id, speciesID: sawara, at: TimeInterval(i))) }
        for i in 0..<3 { hits.append(makeHit(tripID: tripC.id, speciesID: tai, at: TimeInterval(100 + i))) }

        let summary = TripAnalytics.summary(trips: [tripA, zeroTrip, tripC], hits: hits)
        XCTAssertEqual(summary.tripCount, 3, "ゼロ釣行も釣行数に数える")
        XCTAssertEqual(summary.totalCount, 8)
        XCTAssertEqual(summary.averagePerTrip, 8.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(summary.bestTripCount, 5)
        XCTAssertEqual(summary.bestTripID, tripA.id)
    }

    func testSummaryExcludesDeletedHitsAndHitsOfOtherTrips() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 6))
        let hits = [
            makeHit(tripID: trip.id, speciesID: sawara, at: 0),
            makeHit(tripID: trip.id, speciesID: sawara, at: 1, deleted: true),
            makeHit(tripID: UUID(), speciesID: sawara, at: 2) // 対象外の釣行のヒット
        ]
        let summary = TripAnalytics.summary(trips: [trip], hits: hits)
        XCTAssertEqual(summary.totalCount, 1)
        XCTAssertEqual(summary.bestTripCount, 1)
    }

    func testSummaryBestTripTieBreaksByEarliestStart() {
        let later = makeTrip(startedAt: makeDate(2026, 12, 9, 6))
        let earlier = makeTrip(startedAt: makeDate(2026, 12, 7, 6))
        var hits: [Hit] = []
        for i in 0..<2 {
            hits.append(makeHit(tripID: later.id, speciesID: sawara, at: TimeInterval(i)))
            hits.append(makeHit(tripID: earlier.id, speciesID: sawara, at: TimeInterval(10 + i)))
        }
        // 入力順は後発を先に渡しても、同数なら開始が早い方が自己ベスト
        let summary = TripAnalytics.summary(trips: [later, earlier], hits: hits)
        XCTAssertEqual(summary.bestTripCount, 2)
        XCTAssertEqual(summary.bestTripID, earlier.id)
    }

    // MARK: - 魚種別

    func testSpeciesBreakdownCountsSharesAndKept() {
        let tripID = UUID()
        let hits = [
            makeHit(tripID: tripID, speciesID: sawara, at: 0),
            makeHit(tripID: tripID, speciesID: sawara, at: 1),
            makeHit(tripID: tripID, speciesID: sawara, at: 2, kept: false),
            makeHit(tripID: tripID, speciesID: tai, at: 3)
        ]
        let breakdown = TripAnalytics.speciesBreakdown(hits: hits)
        XCTAssertEqual(breakdown.count, 2)
        XCTAssertEqual(breakdown[0].speciesID, sawara, "多い順")
        XCTAssertEqual(breakdown[0].count, 3)
        XCTAssertEqual(breakdown[0].keptCount, 2, "リリース分はキープ数に入らない")
        XCTAssertEqual(breakdown[0].share, 0.75, accuracy: 0.0001)
        XCTAssertEqual(breakdown[1].speciesID, tai)
        XCTAssertEqual(breakdown[1].share, 0.25, accuracy: 0.0001)
    }

    func testSpeciesBreakdownEmptyWhenNoValidHits() {
        XCTAssertTrue(TripAnalytics.speciesBreakdown(hits: []).isEmpty)
        let deleted = [makeHit(tripID: UUID(), speciesID: sawara, at: 0, deleted: true)]
        XCTAssertTrue(TripAnalytics.speciesBreakdown(hits: deleted).isEmpty)
    }

    // MARK: - 月別

    func testMonthlyIncludesZeroTripMonth() {
        let dec = makeTrip(startedAt: makeDate(2026, 12, 7, 6))
        let janZero = makeTrip(startedAt: makeDate(2027, 1, 10, 6))
        var hits: [Hit] = []
        for i in 0..<4 { hits.append(makeHit(tripID: dec.id, speciesID: sawara, at: TimeInterval(i))) }

        let monthly = TripAnalytics.monthly(trips: [dec, janZero], hits: hits)
        XCTAssertEqual(monthly.count, 2)
        XCTAssertEqual(monthly[0], TripAnalytics.MonthTotal(year: 2026, month: 12, tripCount: 1, totalCount: 4))
        XCTAssertEqual(monthly[1], TripAnalytics.MonthTotal(year: 2027, month: 1, tripCount: 1, totalCount: 0),
                       "ゼロ釣行の月も釣行数だけ立つ")
    }

    func testMonthlyUsesTripTimeZoneForMonthBoundary() {
        // 同じ絶対時刻（2026-12-31 16:30 UTC）でも、保持 TZ で月が変わる
        let instant = makeDate(2026, 12, 31, 16, 30, timeZoneID: "UTC")
        let tokyoTrip = makeTrip(startedAt: instant, timeZoneID: "Asia/Tokyo") // 現地 2027/1/1
        let utcTrip = makeTrip(startedAt: instant, timeZoneID: "UTC")          // 現地 2026/12/31

        let monthly = TripAnalytics.monthly(trips: [tokyoTrip, utcTrip], hits: [])
        XCTAssertEqual(monthly.count, 2)
        XCTAssertEqual(monthly[0].year, 2026)
        XCTAssertEqual(monthly[0].month, 12)
        XCTAssertEqual(monthly[1].year, 2027)
        XCTAssertEqual(monthly[1].month, 1)
    }

    func testMonthlyIsAscendingRegardlessOfInputOrder() {
        let mar = makeTrip(startedAt: makeDate(2027, 3, 1, 6))
        let jan = makeTrip(startedAt: makeDate(2027, 1, 1, 6))
        let monthly = TripAnalytics.monthly(trips: [mar, jan], hits: [])
        XCTAssertEqual(monthly.map(\.month), [1, 3])
    }

    // MARK: - 時間帯別

    func testHourlyAlwaysReturns24Buckets() {
        let hourly = TripAnalytics.hourly(hits: [])
        XCTAssertEqual(hourly.count, 24)
        XCTAssertEqual(hourly.map(\.hour), Array(0..<24))
        XCTAssertTrue(hourly.allSatisfy { $0.count == 0 })
    }

    func testHourlyUsesHitTimeZone() {
        // 2026-12-07 00:30 UTC = 東京では 09:30
        let instant = makeDate(2026, 12, 7, 0, 30, timeZoneID: "UTC")
        let tripID = UUID()
        let hits = [
            makeTimedHit(tripID: tripID, speciesID: sawara, caughtAt: instant, timeZoneID: "Asia/Tokyo"),
            makeTimedHit(tripID: tripID, speciesID: sawara, caughtAt: instant, timeZoneID: "UTC")
        ]
        let hourly = TripAnalytics.hourly(hits: hits)
        XCTAssertEqual(hourly[9].count, 1, "東京の TZ では9時台")
        XCTAssertEqual(hourly[0].count, 1, "UTC の TZ では0時台")
        XCTAssertEqual(hourly.reduce(0) { $0 + $1.count }, 2)
    }

    func testHourlyExcludesDeletedHits() {
        let tripID = UUID()
        let hits = [
            makeTimedHit(tripID: tripID, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 10)),
            makeTimedHit(tripID: tripID, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 10, 30), deleted: true)
        ]
        let hourly = TripAnalytics.hourly(hits: hits)
        XCTAssertEqual(hourly[10].count, 1)
        XCTAssertEqual(hourly.reduce(0) { $0 + $1.count }, 1)
    }
}

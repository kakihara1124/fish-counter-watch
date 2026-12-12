import XCTest
@testable import FishingCore

/// 高度分析（TideAnalytics）のテスト。
/// 意味論の固定ポイント: pond は潮分析から除外／スナップショット無しは
/// 黙って混ぜない／日付・時刻はレコード保持 TZ 基準／事実の集計のみ。
final class TideAnalyticsTests: XCTestCase {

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

    private func makeTrip(
        startedAt: Date,
        timeZoneID: String = "Asia/Tokyo",
        kind: TripKind = .boat,
        fieldID: UUID? = nil,
        placeID: UUID? = nil,
        snapshot: TideSnapshot? = nil
    ) -> Trip {
        let trip = Trip(
            startedAt: startedAt, timeZoneID: timeZoneID, kind: kind, fieldID: fieldID)
        trip.placeID = placeID
        trip.tideSnapshot = snapshot
        return trip
    }

    private func makeTimedHit(
        tripID: UUID, speciesID: UUID, caughtAt: Date,
        timeZoneID: String = "Asia/Tokyo", kept: Bool = true,
        deleted: Bool = false, sizeCm: Double? = nil
    ) -> Hit {
        let hit = Hit(
            tripID: tripID, speciesID: speciesID, caughtAt: caughtAt,
            timeZoneID: timeZoneID, isKept: kept, sizeCm: sizeCm
        )
        hit.isLogicallyDeleted = deleted
        return hit
    }

    /// 2026-12-07（東京）: 干潮 03:00 → 満潮 09:00 → 干潮 15:00 → 満潮 21:00。
    private func standardSnapshot(tideName: String? = "大潮") -> TideSnapshot {
        TideSnapshot(
            stationID: "QS",
            highTide1: makeDate(2026, 12, 7, 9),
            lowTide1: makeDate(2026, 12, 7, 3),
            highTide2: makeDate(2026, 12, 7, 21),
            lowTide2: makeDate(2026, 12, 7, 15),
            moonAge: 17.0,
            tideName: tideName
        )
    }

    // MARK: - 空データ

    func testAllFunctionsEmpty() {
        XCTAssertTrue(TideAnalytics.tideNameBreakdown(trips: [], hits: []).isEmpty)
        let distribution = TideAnalytics.turningPointDistribution(trips: [], hits: [])
        XCTAssertEqual(distribution.count, 14, "常に 2種別×7バケット")
        XCTAssertTrue(distribution.allSatisfy { $0.count == 0 })
        let matrix = TideAnalytics.tidePhaseHourlyMatrix(trips: [], hits: [])
        XCTAssertEqual(matrix.count, 3)
        XCTAssertTrue(matrix.allSatisfy { $0.hourlyCounts.count == 24 && $0.hourlyCounts.allSatisfy { $0 == 0 } })
        XCTAssertTrue(TideAnalytics.dailyCalendar(trips: [], hits: []).isEmpty)
        XCTAssertTrue(TideAnalytics.placeBreakdown(trips: [], hits: []).isEmpty)
        XCTAssertTrue(TideAnalytics.sizeBests(hits: []).isEmpty)
    }

    // MARK: - 潮まわり別

    func testTideNameBreakdownCountsAndOrder() {
        let spring = makeTrip(startedAt: makeDate(2026, 12, 7, 6), snapshot: standardSnapshot())
        let springZero = makeTrip(startedAt: makeDate(2026, 12, 8, 6), snapshot: standardSnapshot())
        let neap = makeTrip(
            startedAt: makeDate(2026, 12, 10, 6), snapshot: standardSnapshot(tideName: "小潮"))
        var hits: [Hit] = []
        for i in 0..<4 {
            hits.append(makeTimedHit(tripID: spring.id, speciesID: sawara,
                                     caughtAt: makeDate(2026, 12, 7, 7, i)))
        }
        for i in 0..<2 {
            hits.append(makeTimedHit(tripID: neap.id, speciesID: tai,
                                     caughtAt: makeDate(2026, 12, 10, 7, i)))
        }
        let result = TideAnalytics.tideNameBreakdown(
            trips: [neap, springZero, spring], hits: hits)
        XCTAssertEqual(result.map(\.tideName), ["大潮", "小潮"], "暦順（大潮→小潮）")
        XCTAssertEqual(result[0].tripCount, 2, "ゼロ釣行も釣行数に数える")
        XCTAssertEqual(result[0].totalCount, 4)
        XCTAssertEqual(result[0].averagePerTrip, 2.0, accuracy: 0.0001)
        XCTAssertEqual(result[1].tripCount, 1)
        XCTAssertEqual(result[1].totalCount, 2)
    }

    func testTideNameBreakdownExcludesPondAndSnapshotless() {
        let pondFieldID = UUID()
        let normal = makeTrip(startedAt: makeDate(2026, 12, 7, 6), snapshot: standardSnapshot())
        let pondKind = makeTrip(
            startedAt: makeDate(2026, 12, 7, 6), kind: .pond, snapshot: standardSnapshot())
        let pondField = makeTrip(
            startedAt: makeDate(2026, 12, 7, 6), kind: .shore,
            fieldID: pondFieldID, snapshot: standardSnapshot())
        let noSnapshot = makeTrip(startedAt: makeDate(2026, 12, 7, 6))
        let noName = makeTrip(
            startedAt: makeDate(2026, 12, 7, 6), snapshot: standardSnapshot(tideName: nil))
        let trips = [normal, pondKind, pondField, noSnapshot, noName]
        let hits = trips.map {
            makeTimedHit(tripID: $0.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 7))
        }
        let result = TideAnalytics.tideNameBreakdown(
            trips: trips, hits: hits, pondFieldIDs: [pondFieldID])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].tripCount, 1, "pond（kind／フィールド種別）・スナップショット無し・潮名無しは対象外")
        XCTAssertEqual(result[0].totalCount, 1)
    }

    // MARK: - 転流点ヒット分布

    func testTurningPointDistributionNearestEventAndKind() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        let hits = [
            // 満潮 09:00 の10分後 → 満潮まわり・中心バケット 0
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9, 10)),
            // 満潮 09:00 の40分前 → 満潮まわり・バケット -1（30〜90分前）
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 8, 20)),
            // 干潮 15:00 の2時間10分後 → 干潮まわり・バケット +2
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 17, 10)),
            // 論理削除は数えない
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9, 5),
                         deleted: true),
        ]
        let result = TideAnalytics.turningPointDistribution(trips: [trip], hits: hits)
        func count(_ kind: TideEventKind, _ offset: Int) -> Int {
            result.first { $0.eventKind == kind && $0.offsetHour == offset }!.count
        }
        XCTAssertEqual(count(.high, 0), 1)
        XCTAssertEqual(count(.high, -1), 1)
        XCTAssertEqual(count(.low, 2), 1)
        XCTAssertEqual(result.reduce(0) { $0 + $1.count }, 3, "削除分は入らない")
    }

    func testTurningPointDistributionExcludesHitsBeyondRange() {
        // 満潮が1回だけのスナップショット: 11時間後のヒットは ±3.5時間の範囲外
        let snapshot = TideSnapshot(
            stationID: "QS", highTide1: makeDate(2026, 12, 7, 9), tideName: "大潮")
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: snapshot)
        let hits = [
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 20)),
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9, 20)),
        ]
        let result = TideAnalytics.turningPointDistribution(trips: [trip], hits: hits)
        XCTAssertEqual(result.reduce(0) { $0 + $1.count }, 1, "範囲外のヒットは入らない")
        XCTAssertEqual(
            result.first { $0.eventKind == .high && $0.offsetHour == 0 }!.count, 1)
    }

    /// 小-1: バケットは半開区間（下限含む・上限含まない）。
    /// +30分ちょうどは +1、−30分ちょうどは 0、−210分は −3、+210分は範囲外。
    func testTurningPointBucketBoundariesAreHalfOpen() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        let hits = [
            // 満潮 09:00 のちょうど+30分 → バケット +1
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9, 30)),
            // 満潮 09:00 のちょうど−30分 → バケット 0
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 8, 30)),
            // 干潮 03:00 のちょうど−210分（前日23:30）→ バケット −3
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 6, 23, 30)),
            // 満潮 21:00 のちょうど+210分（翌日00:30）→ 範囲外
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 8, 0, 30)),
        ]
        let result = TideAnalytics.turningPointDistribution(trips: [trip], hits: hits)
        func count(_ kind: TideEventKind, _ offset: Int) -> Int {
            result.first { $0.eventKind == kind && $0.offsetHour == offset }!.count
        }
        XCTAssertEqual(count(.high, 1), 1, "+30分ちょうどは +1")
        XCTAssertEqual(count(.high, 0), 1, "−30分ちょうどは 0")
        XCTAssertEqual(count(.low, -3), 1, "−210分は −3")
        XCTAssertEqual(result.reduce(0) { $0 + $1.count }, 3, "+210分は範囲外")
        XCTAssertEqual(
            TideAnalytics.turningPointOutOfRangeCount(trips: [trip], hits: hits), 1)
    }

    /// 中-2: 範囲外件数はイベントがある釣行の範囲外ヒットだけを数え、
    /// イベントなし・pond は数えない。
    func testTurningPointOutOfRangeCount() {
        let snapshot = TideSnapshot(
            stationID: "QS", highTide1: makeDate(2026, 12, 7, 9), tideName: "大潮")
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: snapshot)
        let eventless = makeTrip(
            startedAt: makeDate(2026, 12, 7, 2),
            snapshot: TideSnapshot(stationID: "QS", tideName: "大潮"))
        let pond = makeTrip(
            startedAt: makeDate(2026, 12, 7, 2), kind: .pond, snapshot: standardSnapshot())
        let hits = [
            // 11時間後 → 範囲外として数える
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 20)),
            // 範囲内は数えない
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9, 20)),
            // イベントなしは「範囲外」ではなく材料なし → 数えない
            makeTimedHit(tripID: eventless.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 20)),
            // pond は数えない
            makeTimedHit(tripID: pond.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 20)),
        ]
        XCTAssertEqual(
            TideAnalytics.turningPointOutOfRangeCount(
                trips: [trip, eventless, pond], hits: hits), 1)
    }

    /// 小-2: 同一 ID の Trip が重複して渡されてもクラッシュしない。
    func testTurningPointAndMatrixTolerateDuplicateTripIDs() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        let hits = [
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9, 10)),
        ]
        let distribution = TideAnalytics.turningPointDistribution(
            trips: [trip, trip], hits: hits)
        XCTAssertEqual(distribution.reduce(0) { $0 + $1.count }, 1)
        let matrix = TideAnalytics.tidePhaseHourlyMatrix(trips: [trip, trip], hits: hits)
        XCTAssertEqual(matrix.flatMap(\.hourlyCounts).reduce(0, +), 1)
    }

    func testTurningPointDistributionExcludesPondAndEventless() {
        let pond = makeTrip(
            startedAt: makeDate(2026, 12, 7, 2), kind: .pond, snapshot: standardSnapshot())
        let eventless = makeTrip(
            startedAt: makeDate(2026, 12, 7, 2),
            snapshot: TideSnapshot(stationID: "QS", tideName: "大潮")) // 満干潮時刻なし
        let hits = [
            makeTimedHit(tripID: pond.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9)),
            makeTimedHit(tripID: eventless.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 9)),
        ]
        let result = TideAnalytics.turningPointDistribution(trips: [pond, eventless], hits: hits)
        XCTAssertTrue(result.allSatisfy { $0.count == 0 })
    }

    // MARK: - 潮×時間帯クロス集計

    func testTidePhaseClassification() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        // 干潮03:00→満潮09:00 の間 = 上げ
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 6), trip: trip), .rising)
        // 満潮09:00→干潮15:00 の間 = 下げ
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 12), trip: trip), .falling)
        // 最初のイベント（干潮03:00）より前 = 判定不能
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 1), trip: trip), .unknown)
        // 最後のイベント（満潮21:00）より後 = 判定不能
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 23), trip: trip), .unknown)
        // スナップショット無し = 判定不能
        let bare = makeTrip(startedAt: makeDate(2026, 12, 7, 2))
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 6), trip: bare), .unknown)
    }

    /// 小-3: ヒットが満干潮時刻ちょうど、または前後イベントが同種の場合は判定不能。
    func testTidePhaseBoundariesAreUnknown() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        // 満潮 09:00 ちょうど: previous と next が同一イベントになり判定不能
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 9), trip: trip), .unknown)
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 3), trip: trip), .unknown)
        // 満潮→満潮（スナップショットの欠けで起こりうる同種区間）も判定不能
        let highOnly = makeTrip(
            startedAt: makeDate(2026, 12, 7, 2),
            snapshot: TideSnapshot(
                stationID: "QS",
                highTide1: makeDate(2026, 12, 7, 9),
                highTide2: makeDate(2026, 12, 7, 21),
                tideName: "大潮"))
        XCTAssertEqual(TideAnalytics.tidePhase(at: makeDate(2026, 12, 7, 12), trip: highOnly), .unknown)
    }

    func testTidePhaseHourlyMatrix() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        let pond = makeTrip(
            startedAt: makeDate(2026, 12, 7, 2), kind: .pond, snapshot: standardSnapshot())
        let hits = [
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 6, 15)),
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 6, 45)),
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 12, 0)),
            makeTimedHit(tripID: trip.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 23, 30)),
            // pond のヒットは除外
            makeTimedHit(tripID: pond.id, speciesID: sawara, caughtAt: makeDate(2026, 12, 7, 6, 0)),
        ]
        let matrix = TideAnalytics.tidePhaseHourlyMatrix(trips: [trip, pond], hits: hits)
        let rising = matrix.first { $0.phase == .rising }!
        let falling = matrix.first { $0.phase == .falling }!
        let unknown = matrix.first { $0.phase == .unknown }!
        XCTAssertEqual(rising.hourlyCounts[6], 2)
        XCTAssertEqual(falling.hourlyCounts[12], 1)
        XCTAssertEqual(unknown.hourlyCounts[23], 1, "範囲外は判定不能に明示される")
        XCTAssertEqual(matrix.flatMap(\.hourlyCounts).reduce(0, +), 4)
    }

    func testTidePhaseHourlyMatrixUsesHitTimeZone() {
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 2), snapshot: standardSnapshot())
        // 2026-12-07 06:00 UTC = 東京 15:00（下げ区間の終わり際ではなく満潮09:00→干潮15:00 JST の外側）
        // Hit の TZ が UTC なら 6時台に入る
        let instant = makeDate(2026, 12, 7, 6, 0, timeZoneID: "UTC")
        let hit = makeTimedHit(
            tripID: trip.id, speciesID: sawara, caughtAt: instant, timeZoneID: "UTC")
        let matrix = TideAnalytics.tidePhaseHourlyMatrix(trips: [trip], hits: [hit])
        XCTAssertEqual(matrix.flatMap(\.hourlyCounts).reduce(0, +), 1)
        XCTAssertEqual(matrix.map(\.hourlyCounts[6]).reduce(0, +), 1, "UTC の TZ では6時台")
    }

    // MARK: - 実績カレンダー

    func testDailyCalendarGroupsByTripDayInTripTimeZone() {
        let day1 = makeTrip(startedAt: makeDate(2026, 12, 7, 6))
        let day1Second = makeTrip(startedAt: makeDate(2026, 12, 7, 18))
        let day2Zero = makeTrip(startedAt: makeDate(2026, 12, 8, 6))
        var hits: [Hit] = []
        for i in 0..<3 {
            hits.append(makeTimedHit(tripID: day1.id, speciesID: sawara,
                                     caughtAt: makeDate(2026, 12, 7, 7, i)))
        }
        hits.append(makeTimedHit(tripID: day1Second.id, speciesID: tai,
                                 caughtAt: makeDate(2026, 12, 7, 19)))
        let result = TideAnalytics.dailyCalendar(trips: [day2Zero, day1Second, day1], hits: hits)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0], TideAnalytics.DayTotal(
            year: 2026, month: 12, day: 7, tripCount: 2, totalCount: 4))
        XCTAssertEqual(result[1], TideAnalytics.DayTotal(
            year: 2026, month: 12, day: 8, tripCount: 1, totalCount: 0),
            "ゼロ釣行の日も釣行数だけ立つ")
    }

    func testDailyCalendarOvernightTripCountsToStartDay() {
        // 23時に始めて翌日2時に釣れたヒットも、開始日の釣行に数える
        let trip = makeTrip(startedAt: makeDate(2026, 12, 7, 23))
        let hit = makeTimedHit(tripID: trip.id, speciesID: sawara,
                               caughtAt: makeDate(2026, 12, 8, 2))
        let result = TideAnalytics.dailyCalendar(trips: [trip], hits: [hit])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].day, 7)
        XCTAssertEqual(result[0].totalCount, 1)
    }

    func testDailyCalendarTimeZoneBoundary() {
        // 同じ絶対時刻（2026-12-31 16:30 UTC）でも保持 TZ で日が変わる
        let instant = makeDate(2026, 12, 31, 16, 30, timeZoneID: "UTC")
        let tokyoTrip = makeTrip(startedAt: instant, timeZoneID: "Asia/Tokyo") // 現地 2027/1/1
        let utcTrip = makeTrip(startedAt: instant, timeZoneID: "UTC")          // 現地 2026/12/31
        let result = TideAnalytics.dailyCalendar(trips: [tokyoTrip, utcTrip], hits: [])
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].year, 2026)
        XCTAssertEqual(result[0].day, 31)
        XCTAssertEqual(result[1].year, 2027)
        XCTAssertEqual(result[1].day, 1)
    }

    // MARK: - 類似条件デイ・リファレンス

    func testSimilarTripsMatchesKindAndTideName() {
        let reference = makeTrip(startedAt: makeDate(2026, 12, 11, 6), snapshot: standardSnapshot())
        let sameBoth = makeTrip(startedAt: makeDate(2026, 12, 7, 6), snapshot: standardSnapshot())
        let sameKindOtherTide = makeTrip(
            startedAt: makeDate(2026, 12, 8, 6), snapshot: standardSnapshot(tideName: "小潮"))
        let otherKindSameTide = makeTrip(
            startedAt: makeDate(2026, 12, 9, 6), kind: .shore, snapshot: standardSnapshot())
        let noSnapshot = makeTrip(startedAt: makeDate(2026, 12, 10, 6))
        let trips = [reference, sameBoth, sameKindOtherTide, otherKindSameTide, noSnapshot]
        var hits: [Hit] = []
        for i in 0..<5 {
            hits.append(makeTimedHit(tripID: sameBoth.id, speciesID: sawara,
                                     caughtAt: makeDate(2026, 12, 7, 7, i)))
        }
        let result = TideAnalytics.similarTrips(reference: reference, trips: trips, hits: hits)
        XCTAssertEqual(result.map(\.tripID), [sameBoth.id],
                       "種別＋潮まわり名が一致するものだけ（基準自身は含まない）")
        XCTAssertEqual(result[0].totalCount, 5)
        XCTAssertEqual(result[0].tideName, "大潮")
        XCTAssertEqual(result[0].kind, .boat)
    }

    /// 小-7: フィールド種別が pond の釣行は similarTrips からも除外する。
    func testSimilarTripsExcludesPondFieldTrips() {
        let pondFieldID = UUID()
        let reference = makeTrip(startedAt: makeDate(2026, 12, 11, 6), snapshot: standardSnapshot())
        let sameBoth = makeTrip(startedAt: makeDate(2026, 12, 7, 6), snapshot: standardSnapshot())
        let pondField = makeTrip(
            startedAt: makeDate(2026, 12, 8, 6), kind: .boat,
            fieldID: pondFieldID, snapshot: standardSnapshot())
        let pondKind = makeTrip(
            startedAt: makeDate(2026, 12, 9, 6), kind: .pond, snapshot: standardSnapshot())
        let result = TideAnalytics.similarTrips(
            reference: reference,
            trips: [reference, sameBoth, pondField, pondKind],
            hits: [], pondFieldIDs: [pondFieldID])
        XCTAssertEqual(result.map(\.tripID), [sameBoth.id],
                       "pond（フィールド種別・kind とも）は含めない。pondKind は種別不一致でもある")
    }

    func testSimilarTripsWithoutReferenceTideNameMatchesKindOnly() {
        let reference = makeTrip(startedAt: makeDate(2026, 12, 11, 6)) // スナップショット無し
        let boatA = makeTrip(startedAt: makeDate(2026, 12, 9, 6), snapshot: standardSnapshot())
        let boatB = makeTrip(startedAt: makeDate(2026, 12, 10, 6))
        let shore = makeTrip(startedAt: makeDate(2026, 12, 10, 6), kind: .shore)
        let result = TideAnalytics.similarTrips(
            reference: reference, trips: [reference, boatA, boatB, shore], hits: [])
        XCTAssertEqual(result.map(\.tripID), [boatB.id, boatA.id], "新しい順")
    }

    // MARK: - 場所別

    func testPlaceBreakdownIncludesUnsetAsOneBucket() {
        let placeA = UUID()
        let placeB = UUID()
        let tripA = makeTrip(startedAt: makeDate(2026, 12, 7, 6), placeID: placeA)
        let tripA2 = makeTrip(startedAt: makeDate(2026, 12, 8, 6), placeID: placeA)
        let tripB = makeTrip(startedAt: makeDate(2026, 12, 9, 6), placeID: placeB)
        let tripUnset = makeTrip(startedAt: makeDate(2026, 12, 10, 6))
        var hits: [Hit] = []
        for i in 0..<3 {
            hits.append(makeTimedHit(tripID: tripA.id, speciesID: sawara,
                                     caughtAt: makeDate(2026, 12, 7, 7, i)))
        }
        for i in 0..<2 {
            hits.append(makeTimedHit(tripID: tripB.id, speciesID: sawara,
                                     caughtAt: makeDate(2026, 12, 9, 7, i)))
        }
        hits.append(makeTimedHit(tripID: tripUnset.id, speciesID: sawara,
                                 caughtAt: makeDate(2026, 12, 10, 7)))
        let result = TideAnalytics.placeBreakdown(
            trips: [tripUnset, tripB, tripA2, tripA], hits: hits)
        XCTAssertEqual(result.count, 3)
        // 中-1: 並びは1回平均の高い順（B: 2.0 → A: 1.5 → 未設定: 1.0）
        XCTAssertEqual(result[0].placeID, placeB)
        XCTAssertEqual(result[0].tripCount, 1)
        XCTAssertEqual(result[0].totalCount, 2)
        XCTAssertEqual(result[0].averagePerTrip, 2.0, accuracy: 0.0001)
        XCTAssertEqual(result[1].placeID, placeA)
        XCTAssertEqual(result[1].tripCount, 2)
        XCTAssertEqual(result[1].totalCount, 3)
        XCTAssertEqual(result[1].averagePerTrip, 1.5, accuracy: 0.0001)
        XCTAssertNil(result[2].placeID, "未設定は1区分として立つ")
        XCTAssertEqual(result[2].totalCount, 1)
    }

    func testPlaceBreakdownAverageTieBreaksByTotalCount() {
        // 平均が同点（2.0）なら総匹数の多い順に決定的に並ぶ
        let placeA = UUID()
        let placeB = UUID()
        let tripA = makeTrip(startedAt: makeDate(2026, 12, 7, 6), placeID: placeA)
        let tripB1 = makeTrip(startedAt: makeDate(2026, 12, 8, 6), placeID: placeB)
        let tripB2 = makeTrip(startedAt: makeDate(2026, 12, 9, 6), placeID: placeB)
        var hits: [Hit] = []
        for i in 0..<2 {
            hits.append(makeTimedHit(tripID: tripA.id, speciesID: sawara,
                                     caughtAt: makeDate(2026, 12, 7, 7, i)))
        }
        for (trip, day) in [(tripB1, 8), (tripB2, 9)] {
            for i in 0..<2 {
                hits.append(makeTimedHit(tripID: trip.id, speciesID: sawara,
                                         caughtAt: makeDate(2026, 12, day, 7, i)))
            }
        }
        let result = TideAnalytics.placeBreakdown(trips: [tripA, tripB1, tripB2], hits: hits)
        XCTAssertEqual(result.map(\.averagePerTrip), [2.0, 2.0])
        XCTAssertEqual(result[0].placeID, placeB, "平均同点は総匹数の多い順")
        XCTAssertEqual(result[0].totalCount, 4)
        XCTAssertEqual(result[1].placeID, placeA)
    }

    // MARK: - サイズベスト

    func testSizeBestsPicksMaxPerSpecies() {
        let tripID = UUID()
        let hits = [
            makeTimedHit(tripID: tripID, speciesID: sawara,
                         caughtAt: makeDate(2026, 12, 7, 7), sizeCm: 62.5),
            makeTimedHit(tripID: tripID, speciesID: sawara,
                         caughtAt: makeDate(2026, 12, 7, 8), sizeCm: 81.0),
            makeTimedHit(tripID: tripID, speciesID: sawara,
                         caughtAt: makeDate(2026, 12, 7, 9), sizeCm: 70.0),
            makeTimedHit(tripID: tripID, speciesID: tai,
                         caughtAt: makeDate(2026, 12, 7, 10), sizeCm: 45.0),
            // サイズ未記録は対象外
            makeTimedHit(tripID: tripID, speciesID: tai,
                         caughtAt: makeDate(2026, 12, 7, 11)),
            // 論理削除は対象外（最大でも数えない）
            makeTimedHit(tripID: tripID, speciesID: tai,
                         caughtAt: makeDate(2026, 12, 7, 12), deleted: true, sizeCm: 99.0),
        ]
        let result = TideAnalytics.sizeBests(hits: hits)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].speciesID, sawara, "サイズの大きい順")
        XCTAssertEqual(result[0].sizeCm, 81.0, accuracy: 0.0001)
        XCTAssertEqual(result[0].caughtAt, makeDate(2026, 12, 7, 8))
        XCTAssertEqual(result[0].tripID, tripID)
        XCTAssertEqual(result[1].speciesID, tai)
        XCTAssertEqual(result[1].sizeCm, 45.0, accuracy: 0.0001)
    }

    func testSizeBestsTieBreaksByEarliest() {
        let tripID = UUID()
        let hits = [
            makeTimedHit(tripID: tripID, speciesID: sawara,
                         caughtAt: makeDate(2026, 12, 8, 8), sizeCm: 50.0),
            makeTimedHit(tripID: tripID, speciesID: sawara,
                         caughtAt: makeDate(2026, 12, 7, 8), sizeCm: 50.0),
        ]
        let result = TideAnalytics.sizeBests(hits: hits)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].caughtAt, makeDate(2026, 12, 7, 8), "同サイズは早い方")
    }

    func testSizeBestsEmptyWhenNoSizesRecorded() {
        let hit = makeTimedHit(tripID: UUID(), speciesID: sawara,
                               caughtAt: makeDate(2026, 12, 7, 8))
        XCTAssertTrue(TideAnalytics.sizeBests(hits: [hit]).isEmpty)
    }
}

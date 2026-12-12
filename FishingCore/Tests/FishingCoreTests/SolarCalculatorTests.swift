import XCTest
@testable import FishingCore

/// 太陽計算（NOAA 近似）のテスト。
///
/// 期待値は独立実装 astral 3.2（Python）で生成した日の出・日の入り時刻。
/// 自前実装同士の照合ではないため、アルゴリズムの取り違えを検出できる。
/// 照合条件: astral の LocationInfo に同じ緯度・経度・タイムゾーンを与え、
/// sun() / sunrise() / sunset() で取得（2026-12-12 生成）。
/// NOAA 近似と astral の差は最大でも 67 秒（横浜・春分の日の出）だったため、
/// 許容差は 150 秒に置く（実装の退行検出には十分に小さい）。
final class SolarCalculatorTests: XCTestCase {

    private let tolerance: TimeInterval = 150

    private func localDate(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int, _ minute: Int, _ second: Int = 0,
        timeZoneID: String
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID)!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        ))!
    }

    private func assertSunTimes(
        latitude: Double, longitude: Double, timeZoneID: String,
        date: (Int, Int, Int),
        expectedSunrise: (Int, Int, Int),
        expectedSunset: (Int, Int, Int),
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let tz = TimeZone(identifier: timeZoneID)!
        let noon = localDate(date.0, date.1, date.2, 12, 0, timeZoneID: timeZoneID)
        let times = SolarCalculator.sunTimes(
            on: noon, latitude: latitude, longitude: longitude, timeZone: tz
        )
        let unwrapped = try? XCTUnwrap(times, file: file, line: line)
        guard let unwrapped else { return }
        let sunrise = localDate(
            date.0, date.1, date.2,
            expectedSunrise.0, expectedSunrise.1, expectedSunrise.2,
            timeZoneID: timeZoneID
        )
        let sunset = localDate(
            date.0, date.1, date.2,
            expectedSunset.0, expectedSunset.1, expectedSunset.2,
            timeZoneID: timeZoneID
        )
        XCTAssertEqual(
            unwrapped.sunrise.timeIntervalSince(sunrise), 0,
            accuracy: tolerance, "日の出が期待値から外れている",
            file: file, line: line
        )
        XCTAssertEqual(
            unwrapped.sunset.timeIntervalSince(sunset), 0,
            accuracy: tolerance, "日の入りが期待値から外れている",
            file: file, line: line
        )
        XCTAssertLessThan(unwrapped.sunrise, unwrapped.sunset, file: file, line: line)
    }

    // MARK: - 既知値照合

    /// 横浜・夏至（2026-06-21）: 日の出 04:26:46 / 日の入り 18:59:36 JST。
    func testYokohamaSummerSolstice() {
        assertSunTimes(
            latitude: 35.4437, longitude: 139.6380, timeZoneID: "Asia/Tokyo",
            date: (2026, 6, 21),
            expectedSunrise: (4, 26, 46), expectedSunset: (18, 59, 36)
        )
    }

    /// 横浜・冬至（2026-12-21）: 日の出 06:46:41 / 日の入り 16:31:57 JST。
    func testYokohamaWinterSolstice() {
        assertSunTimes(
            latitude: 35.4437, longitude: 139.6380, timeZoneID: "Asia/Tokyo",
            date: (2026, 12, 21),
            expectedSunrise: (6, 46, 41), expectedSunset: (16, 31, 57)
        )
    }

    /// 横浜・春分（2026-03-20）: 日の出 05:46:01 / 日の入り 17:52:31 JST。
    func testYokohamaEquinox() {
        assertSunTimes(
            latitude: 35.4437, longitude: 139.6380, timeZoneID: "Asia/Tokyo",
            date: (2026, 3, 20),
            expectedSunrise: (5, 46, 1), expectedSunset: (17, 52, 31)
        )
    }

    /// 札幌・元日（2026-01-01）: 日の出 07:06:23 / 日の入り 16:09:41 JST。
    func testSapporoNewYear() {
        assertSunTimes(
            latitude: 43.0618, longitude: 141.3545, timeZoneID: "Asia/Tokyo",
            date: (2026, 1, 1),
            expectedSunrise: (7, 6, 23), expectedSunset: (16, 9, 41)
        )
    }

    /// 那覇・夏（2026-08-15）: 日の出 06:01:43 / 日の入り 19:05:36 JST。
    func testNahaSummer() {
        assertSunTimes(
            latitude: 26.2124, longitude: 127.6809, timeZoneID: "Asia/Tokyo",
            date: (2026, 8, 15),
            expectedSunrise: (6, 1, 43), expectedSunset: (19, 5, 36)
        )
    }

    /// シンガポール・春分（2026-03-20）: 日の出 07:09:10 / 日の入り 19:15:18 SGT。
    /// 日本国外・低緯度・別タイムゾーンでも現地時刻で一致することの確認。
    func testSingaporeEquinox() {
        assertSunTimes(
            latitude: 1.3521, longitude: 103.8198, timeZoneID: "Asia/Singapore",
            date: (2026, 3, 20),
            expectedSunrise: (7, 9, 10), expectedSunset: (19, 15, 18)
        )
    }

    /// シドニー・夏至（2026-12-21、南半球の夏）: 日の出 05:40:53 / 日の入り 20:05:11 AEDT。
    func testSydneySummerSolstice() {
        assertSunTimes(
            latitude: -33.8688, longitude: 151.2093, timeZoneID: "Australia/Sydney",
            date: (2026, 12, 21),
            expectedSunrise: (5, 40, 53), expectedSunset: (20, 5, 11)
        )
    }

    // MARK: - 定義できないケース（フォールバック前提）

    /// ロングイェールビーン（北緯78.2°）・夏至は白夜で日の出／日の入りなし → nil。
    /// astral でも "Sun is always above the horizon" になることを確認済み。
    func testPolarDayReturnsNil() {
        let tz = TimeZone(identifier: "Europe/Oslo")!
        let date = localDate(2026, 6, 21, 12, 0, timeZoneID: "Europe/Oslo")
        XCTAssertNil(SolarCalculator.sunTimes(
            on: date, latitude: 78.2232, longitude: 15.6267, timeZone: tz
        ))
        XCTAssertNil(SolarCalculator.isNight(
            at: date, latitude: 78.2232, longitude: 15.6267, timeZone: tz
        ))
    }

    /// 同地点・冬（2026-01-15）は極夜で日の出／日の入りなし → nil。
    /// astral でも "Sun is always below the horizon" になることを確認済み。
    func testPolarNightReturnsNil() {
        let tz = TimeZone(identifier: "Europe/Oslo")!
        let date = localDate(2026, 1, 15, 12, 0, timeZoneID: "Europe/Oslo")
        XCTAssertNil(SolarCalculator.sunTimes(
            on: date, latitude: 78.2232, longitude: 15.6267, timeZone: tz
        ))
    }

    /// 不正な座標は nil（呼び出し側が固定時刻にフォールバックする）。
    func testInvalidCoordinateReturnsNil() {
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        let date = localDate(2026, 6, 21, 12, 0, timeZoneID: "Asia/Tokyo")
        XCTAssertNil(SolarCalculator.sunTimes(
            on: date, latitude: 91, longitude: 139.6380, timeZone: tz
        ))
        XCTAssertNil(SolarCalculator.sunTimes(
            on: date, latitude: 35.4437, longitude: 181, timeZone: tz
        ))
        XCTAssertNil(SolarCalculator.sunTimes(
            on: date, latitude: .nan, longitude: 139.6380, timeZone: tz
        ))
    }

    // MARK: - 夜判定

    /// 横浜の夏至: 正午は昼、日の入り（18:59）後の 19:30 は夜、
    /// 日の出（04:26）前の 04:00 は夜。
    func testIsNightYokohamaSummerSolstice() {
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        let lat = 35.4437, lon = 139.6380
        XCTAssertEqual(
            SolarCalculator.isNight(
                at: localDate(2026, 6, 21, 12, 0, timeZoneID: "Asia/Tokyo"),
                latitude: lat, longitude: lon, timeZone: tz
            ), false
        )
        XCTAssertEqual(
            SolarCalculator.isNight(
                at: localDate(2026, 6, 21, 19, 30, timeZoneID: "Asia/Tokyo"),
                latitude: lat, longitude: lon, timeZone: tz
            ), true
        )
        XCTAssertEqual(
            SolarCalculator.isNight(
                at: localDate(2026, 6, 21, 4, 0, timeZoneID: "Asia/Tokyo"),
                latitude: lat, longitude: lon, timeZone: tz
            ), true
        )
    }

    /// 横浜の冬至は日の入りが 16:31 と早く、固定 18:00 判定とは結果が変わる
    /// （17:00 は夜、16:00 は昼）ことの確認。今回の置き換えの要点。
    func testIsNightYokohamaWinterSolsticeDiffersFromFixedHours() {
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        let lat = 35.4437, lon = 139.6380
        XCTAssertEqual(
            SolarCalculator.isNight(
                at: localDate(2026, 12, 21, 17, 0, timeZoneID: "Asia/Tokyo"),
                latitude: lat, longitude: lon, timeZone: tz
            ), true
        )
        XCTAssertEqual(
            SolarCalculator.isNight(
                at: localDate(2026, 12, 21, 16, 0, timeZoneID: "Asia/Tokyo"),
                latitude: lat, longitude: lon, timeZone: tz
            ), false
        )
    }
}

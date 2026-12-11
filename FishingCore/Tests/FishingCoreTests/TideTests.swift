import XCTest
@testable import FishingCore

/// 潮汐データ基盤（技術設計書 §4）のテスト。
///
/// フィクスチャは気象庁の実データそのもの（捏造なし）。
/// - 出典: https://www.data.jma.go.jp/kaiyou/data/db/tide/suisan/txt/2026/QS.txt （横浜）
///         https://www.data.jma.go.jp/kaiyou/data/db/tide/suisan/txt/2026/TX.txt （多度津）
/// - 取得日時: 2026-12-11
/// - 年間ファイルから対象日の行だけを抜粋したもの（行の内容は無改変）。
///   QS: 2026-01-02 / 12-06 / 12-07 / 12-08、TX: 2026-01-03 / 12-25。
/// - QS 2026-12-06 は気象庁の地点ページ表示（満潮 3:48/158・14:22/168、
///   干潮 8:51/107・21:31/31）とも照合済み。
final class TideTests: XCTestCase {

    private func fixtureText(_ name: String) throws -> String {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func jstDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .asiaTokyo
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))!
    }

    // MARK: - パーサ（実データ）

    func testParseYokohamaFixture() throws {
        let days = try JMATideParser.parse(try fixtureText("jma_QS_2026_excerpt"))
        XCTAssertEqual(days.count, 4)
        XCTAssertTrue(days.allSatisfy { $0.stationID == "QS" })

        let dec6 = try XCTUnwrap(days.first { $0.month == 12 && $0.day == 6 })
        XCTAssertEqual(dec6.year, 2026)
        XCTAssertEqual(dec6.hourlyLevelsCm.count, 24)
        XCTAssertEqual(dec6.hourlyLevelsCm[0], 95)
        XCTAssertEqual(dec6.hourlyLevelsCm[14], 168)

        XCTAssertEqual(dec6.highTides.count, 2)
        XCTAssertEqual(dec6.highTides[0].time, jstDate(2026, 12, 6, 3, 48))
        XCTAssertEqual(dec6.highTides[0].levelCm, 158)
        XCTAssertEqual(dec6.highTides[1].time, jstDate(2026, 12, 6, 14, 22))
        XCTAssertEqual(dec6.highTides[1].levelCm, 168)
        XCTAssertEqual(dec6.lowTides.count, 2)
        XCTAssertEqual(dec6.lowTides[0].time, jstDate(2026, 12, 6, 8, 51))
        XCTAssertEqual(dec6.lowTides[0].levelCm, 107)
        XCTAssertEqual(dec6.lowTides[1].time, jstDate(2026, 12, 6, 21, 31))
        XCTAssertEqual(dec6.lowTides[1].levelCm, 31)
        // イベント列は時刻順
        XCTAssertEqual(dec6.events.map(\.time), dec6.events.map(\.time).sorted())
        XCTAssertNotNil(dec6.tideName)
    }

    func testParseNegativeLevels() throws {
        let qsDays = try JMATideParser.parse(try fixtureText("jma_QS_2026_excerpt"))
        let jan2 = try XCTUnwrap(qsDays.first { $0.month == 1 && $0.day == 2 })
        XCTAssertEqual(jan2.lowTides.count, 2)
        XCTAssertEqual(jan2.lowTides[1].levelCm, -10) // 負の潮位が読めること

        let txDays = try JMATideParser.parse(try fixtureText("jma_TX_2026_excerpt"))
        XCTAssertEqual(txDays.count, 2)
        let dec25 = try XCTUnwrap(txDays.first { $0.month == 12 && $0.day == 25 })
        XCTAssertEqual(dec25.lowTides[0].time, jstDate(2026, 12, 25, 5, 41))
        XCTAssertEqual(dec25.lowTides[0].levelCm, -17)
        XCTAssertEqual(dec25.highTides[0].levelCm, 360)

        let jan3 = try XCTUnwrap(txDays.first { $0.month == 1 && $0.day == 3 })
        XCTAssertEqual(jan3.hourlyLevelsCm[4], -1) // 毎時潮位の負値
        XCTAssertEqual(jan3.hourlyLevelsCm[5], -7)
    }

    func testParseRejectsMalformedLine() {
        XCTAssertThrowsError(try JMATideParser.parse("too short")) { error in
            XCTAssertEqual(error as? JMATideParseError, .invalidLineLength(line: 1, length: 9))
        }
    }

    // MARK: - URL 組み立て

    func testURLBuilder() {
        XCTAssertEqual(
            JMATideURL.url(stationID: "QS", year: 2026)?.absoluteString,
            "https://www.data.jma.go.jp/kaiyou/data/db/tide/suisan/txt/2026/QS.txt"
        )
        XCTAssertNil(JMATideURL.url(stationID: "Q", year: 2026))
        XCTAssertNil(JMATideURL.url(stationID: "QS", year: 1800))
    }

    // MARK: - 地点マスタ・最寄り地点

    func testStationMasterIsComplete() {
        XCTAssertEqual(TideStations.all.count, 239)
        XCTAssertEqual(TideStations.station(id: "QS")?.name, "横浜")
        XCTAssertEqual(TideStations.station(id: "TK")?.name, "東京")
        XCTAssertNil(TideStations.station(id: "ZZ"))
        // 全地点に妥当な座標が入っていること
        XCTAssertTrue(TideStations.all.allSatisfy {
            (24...46).contains($0.latitude) && (122...155).contains($0.longitude)
        })
    }

    func testNearestStation() {
        // 横浜の地点座標そのもの → 横浜
        XCTAssertEqual(TideStations.nearest(latitude: 35.45, longitude: 139.65)?.id, "QS")
        // 稚内の地点座標そのもの → 稚内
        XCTAssertEqual(TideStations.nearest(latitude: 45.40, longitude: 141.6833)?.id, "WN")
        // 候補を絞った純関数としても動くこと
        let subset = TideStations.all.filter { ["WN", "QS"].contains($0.id) }
        XCTAssertEqual(
            TideStations.nearest(latitude: 35.45, longitude: 139.65, among: subset)?.id, "QS"
        )
        XCTAssertNil(TideStations.nearest(latitude: 35.45, longitude: 139.65, among: []))
    }

    func testDistance() {
        // 横浜—東京は約24.6km
        let qs = try! XCTUnwrap(TideStations.station(id: "QS"))
        let tk = try! XCTUnwrap(TideStations.station(id: "TK"))
        let distance = qs.distanceInMeters(latitude: tk.latitude, longitude: tk.longitude)
        XCTAssertEqual(distance, 25_000, accuracy: 3_000)
        XCTAssertEqual(
            qs.distanceInMeters(latitude: qs.latitude, longitude: qs.longitude), 0, accuracy: 0.001
        )
    }

    // MARK: - TideDay → TideSnapshot 変換

    func testSnapshotConversion() throws {
        let days = try JMATideParser.parse(try fixtureText("jma_QS_2026_excerpt"))
        let dec6 = try XCTUnwrap(days.first { $0.month == 12 && $0.day == 6 })
        let snapshot = dec6.tideSnapshot(moonAge: 16.0)
        XCTAssertEqual(snapshot.stationID, "QS")
        XCTAssertEqual(snapshot.highTide1, jstDate(2026, 12, 6, 3, 48))
        XCTAssertEqual(snapshot.highTide1LevelCm, 158)
        XCTAssertEqual(snapshot.lowTide1, jstDate(2026, 12, 6, 8, 51))
        XCTAssertEqual(snapshot.lowTide1LevelCm, 107)
        XCTAssertEqual(snapshot.highTide2, jstDate(2026, 12, 6, 14, 22))
        XCTAssertEqual(snapshot.highTide2LevelCm, 168)
        XCTAssertEqual(snapshot.lowTide2LevelCm, 31)
        XCTAssertEqual(snapshot.moonAge, 16.0)
        XCTAssertTrue(snapshot.hasTurningPoints)
    }

    // MARK: - TideSnapshot 後方互換

    func testSnapshotDecodesLegacyJSONWithoutLevels() throws {
        // 潮位フィールド追加前の JSON（新フィールドなし）が nil で読めること
        let legacy = #"{"stationID":"QS","tideName":"大潮"}"#
        let decoded = try JSONDecoder().decode(TideSnapshot.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.stationID, "QS")
        XCTAssertNil(decoded.highTide1LevelCm)
        XCTAssertNil(decoded.lowTide2LevelCm)
    }

    // MARK: - 月齢

    func testMoonAge() {
        // 基準朔（2000-01-06 18:14 UTC）では月齢 ≒ 0
        let newMoon = Date(timeIntervalSince1970: 947_182_440)
        XCTAssertEqual(MoonAgeCalculator.moonAge(at: newMoon), 0, accuracy: 0.01)
        // 2000-01-21 の満月では月齢 ≒ 14〜15
        let fullMoon = Date(timeIntervalSince1970: 948_434_400) // 2000-01-21 04:40 UTC
        let age = MoonAgeCalculator.moonAge(at: fullMoon)
        XCTAssertTrue((14.0..<15.0).contains(age), "moon age at full moon: \(age)")
        // 常に [0, 朔望月) の範囲
        let arbitrary = MoonAgeCalculator.moonAge(at: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue((0..<MoonAgeCalculator.synodicMonthDays).contains(arbitrary))
    }

    func testTideNameFromMoonAge() {
        XCTAssertEqual(MoonAgeCalculator.tideName(forMoonAge: 0.2), "大潮")
        XCTAssertEqual(MoonAgeCalculator.tideName(forMoonAge: 15.0), "大潮")
        XCTAssertEqual(MoonAgeCalculator.tideName(forMoonAge: 6.0), "小潮")
        XCTAssertEqual(MoonAgeCalculator.tideName(forMoonAge: 8.0), "長潮")
        XCTAssertEqual(MoonAgeCalculator.tideName(forMoonAge: 9.0), "若潮")
        XCTAssertEqual(MoonAgeCalculator.tideName(forMoonAge: 3.0), "中潮")
    }
}

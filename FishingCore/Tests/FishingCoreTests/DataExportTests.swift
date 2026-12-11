import XCTest
import SwiftData
@testable import FishingCore

/// CSV / JSON 書き出しと共有レポート（`DataExport` / `ShareReportData`）のテスト。
/// 座標が含まれないこと、削除済み・孤児データの除外、CSV エスケープ、
/// プランゲート（CSV は Pro のみ）を固定する。
final class DataExportTests: XCTestCase {

    private var context: ModelContext!
    private var repository: TripRepository!

    override func setUpWithError() throws {
        context = try makeInMemoryContext()
        repository = TripRepository(context: context)
    }

    override func tearDown() {
        context = nil
        repository = nil
    }

    /// 座標つき釣行（サワラ2匹・うち1匹リリース＋サイズ）＋場所を用意する。
    private func seedTrip() throws -> (trip: Trip, sawara: Species, place: Place) {
        let sawara = try repository.addSpecies(name: "サワラ")
        let place = try repository.createPlace(
            name: "横浜, 本牧沖", latitude: 35.43, longitude: 139.68
        )
        let trip = try repository.startTrip(
            kind: .boat, latitude: 35.4311, longitude: 139.6811,
            timeZoneID: "Asia/Tokyo",
            startedAt: Date(timeIntervalSince1970: 1_733_270_400), // 2024-12-04 09:00 JST 相当の基準
            currentSpeciesID: sawara.id
        )
        _ = try repository.assignPlace(placeID: place.id, toTrip: trip.id)
        let hit1 = try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            caughtAt: Date(timeIntervalSince1970: 1_733_270_460), sizeCm: 82.5
        )
        _ = hit1
        let hit2 = try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            caughtAt: Date(timeIntervalSince1970: 1_733_270_520)
        )
        _ = try repository.setHitKept(hitID: hit2.id, isKept: false)
        _ = try repository.finishTrip(tripID: trip.id,
                                      endedAt: Date(timeIntervalSince1970: 1_733_274_000))
        return (trip, sawara, place)
    }

    // MARK: - CSV

    func testCSVContainsHeaderAndHitRowsWithoutCoordinates() throws {
        let (trip, _, _) = try seedTrip()
        let csv = DataExport.csv(
            trips: try repository.allTrips(),
            hits: try repository.allValidHits(),
            speciesName: { id in try? repository.speciesName(id: id) },
            placeName: { id in (try? repository.place(id: id))?.name }
        )
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.first, DataExport.csvHeader)
        XCTAssertEqual(lines.count, 3) // ヘッダ + 2ヒット
        XCTAssertTrue(lines[1].contains(trip.id.uuidString))
        XCTAssertTrue(lines[1].contains("サワラ"))
        XCTAssertTrue(lines[1].contains("82.5"))
        XCTAssertTrue(lines[1].contains("キープ"))
        XCTAssertTrue(lines[2].contains("リリース"))
        // 場所名はカンマを含むため引用符エスケープされる
        XCTAssertTrue(csv.contains("\"横浜, 本牧沖\""))
        // 座標は絶対に入らない
        XCTAssertFalse(csv.contains("35.43"))
        XCTAssertFalse(csv.contains("139.68"))
        XCTAssertFalse(csv.contains("緯度"))
        XCTAssertFalse(csv.contains("経度"))
    }

    func testCSVIncludesZeroHitTripRow() throws {
        _ = try repository.startTrip(startedAt: Date(timeIntervalSince1970: 1_000))
        let csv = DataExport.csv(
            trips: try repository.allTrips(),
            hits: [],
            speciesName: { _ in nil },
            placeName: { _ in nil }
        )
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 2) // ヘッダ + ゼロ釣行1行
    }

    func testCSVExcludesDeletedTripsHitsAndOrphans() throws {
        let (trip, sawara, _) = try seedTrip()
        let orphan = makeHit(tripID: UUID(), speciesID: sawara.id, at: 1_733_270_600)
        _ = try repository.deleteTrip(tripID: trip.id)
        let csv = DataExport.csv(
            trips: try repository.allTrips(includeDeleted: true),
            hits: (try repository.hits(tripID: trip.id)) + [orphan],
            speciesName: { _ in "サワラ" },
            placeName: { _ in nil }
        )
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 1) // ヘッダのみ
    }

    func testCSVEscapesQuotesAndNewlines() {
        let row = DataExport.csvRow(["a\"b", "x\ny", "plain"])
        XCTAssertEqual(row, "\"a\"\"b\",\"x\ny\",plain")
    }

    // MARK: - JSON

    func testJSONRoundTripsAndHasNoCoordinateKeys() throws {
        let (trip, sawara, place) = try seedTrip()
        let allSpecies = try context.fetch(FetchDescriptor<Species>())
        let allPlaces = try context.fetch(FetchDescriptor<Place>())
        let data = try DataExport.jsonData(
            trips: try repository.allTrips(),
            hits: try repository.allValidHits(),
            species: allSpecies,
            places: allPlaces,
            exportedAt: Date(timeIntervalSince1970: 1_733_280_000)
        )
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("latitude"))
        XCTAssertFalse(text.contains("longitude"))
        XCTAssertFalse(text.contains("35.4311"))
        XCTAssertFalse(text.contains("139.6811"))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(DataExport.Document.self, from: data)
        XCTAssertEqual(document.trips.map(\.id), [trip.id])
        XCTAssertEqual(document.hits.count, 2)
        XCTAssertEqual(document.hits.first?.speciesID, sawara.id)
        XCTAssertEqual(document.places.map(\.id), [place.id])
        XCTAssertEqual(document.places.first?.name, "横浜, 本牧沖")
        // 復元可能性: ヒット→釣行の参照が閉じている
        XCTAssertTrue(document.hits.allSatisfy { hit in
            document.trips.contains { $0.id == hit.tripID }
        })
    }

    func testJSONExcludesDeletedAndOrphanHits() throws {
        let (trip, sawara, _) = try seedTrip()
        let hits = try repository.hits(tripID: trip.id)
        let deleted = hits[0]
        _ = try repository.deleteHit(hitID: deleted.id)
        let orphan = makeHit(tripID: UUID(), speciesID: sawara.id, at: 1_733_270_600)
        let data = try DataExport.jsonData(
            trips: try repository.allTrips(),
            hits: (try repository.hits(tripID: trip.id)) + [orphan],
            species: [], places: []
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(DataExport.Document.self, from: data)
        XCTAssertEqual(document.hits.count, 1)
        XCTAssertFalse(document.hits.contains { $0.id == deleted.id })
    }

    func testCSVSanitizesFormulaLeadingCells() {
        // 数式として解釈されうる先頭文字は ' で無害化される（中-5）
        XCTAssertEqual(DataExport.csvRow(["=1+1"]), "'=1+1")
        XCTAssertEqual(DataExport.csvRow(["+SUM(A1:A2)"]), "'+SUM(A1:A2)")
        XCTAssertEqual(DataExport.csvRow(["-2+3"]), "'-2+3")
        XCTAssertEqual(DataExport.csvRow(["@場所"]), "'@場所")
        // 通常の値は変えない
        XCTAssertEqual(DataExport.csvRow(["サワラ"]), "サワラ")
        XCTAssertEqual(DataExport.csvRow([""]), "")
    }

    func testCSVHitRowsCarryFullHitDateTimeAcrossMidnight() throws {
        // 日跨ぎ釣行: ヒットの日付が釣行日とずれても失われない（中-5）
        let sawara = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip(
            kind: .boat, timeZoneID: "Asia/Tokyo",
            startedAt: Date(timeIntervalSince1970: 1_733_184_000), // 2024-12-03 09:00 JST
            currentSpeciesID: sawara.id
        )
        try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            // startedAt と同じ基準（1_733_184_000 = 2024-12-03 09:00 JST）から
            // +90,000 秒（25 時間）= 2024-12-04 10:00 JST。
            // 基準定数を startedAt と揃えること。旧値 1_733_270_400 は
            // 2024-12-04 09:00 JST で、+25 時間すると 12-05 になってしまう。
            caughtAt: Date(timeIntervalSince1970: 1_733_184_000 + 90_000)
        )
        let csv = DataExport.csv(
            trips: try repository.allTrips(),
            hits: try repository.allValidHits(),
            speciesName: { _ in "サワラ" },
            placeName: { _ in nil }
        )
        XCTAssertTrue(csv.contains("2024-12-04T10:00:00"),
                      "実際のCSV: \(csv)")
    }

    func testJSONIncludesTideSnapshotTimestampsAndSpeciesOrigin() throws {
        // 重大-3: 潮汐スナップショット全体・createdAt/updatedAt・
        // Species.regionPresetID が書き出しに含まれることを固定する。
        let (trip, _, _) = try seedTrip()
        let snapshot = TideSnapshot(
            stationID: "TK",
            highTide1: Date(timeIntervalSince1970: 1_733_260_000),
            lowTide1: Date(timeIntervalSince1970: 1_733_282_000),
            highTide2: Date(timeIntervalSince1970: 1_733_304_000),
            lowTide2: nil,
            moonAge: 2.1,
            tideName: "中潮"
        )
        _ = try repository.updateTripTideSnapshot(tripID: trip.id, snapshot: snapshot)
        let presetSpecies = try repository.seedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        let allSpecies = try context.fetch(FetchDescriptor<Species>())
        let data = try DataExport.jsonData(
            trips: try repository.allTrips(),
            hits: try repository.allValidHits(),
            species: allSpecies,
            places: []
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(DataExport.Document.self, from: data)

        let exportedTrip = try XCTUnwrap(document.trips.first { $0.id == trip.id })
        XCTAssertEqual(exportedTrip.tideSnapshot, snapshot)
        XCTAssertEqual(exportedTrip.tideSnapshot?.stationID, "TK")
        XCTAssertEqual(exportedTrip.tideSnapshot?.moonAge, 2.1)
        XCTAssertEqual(exportedTrip.tideSnapshot?.tideName, "中潮")
        let storedTrip = try XCTUnwrap(repository.trip(id: trip.id))
        // JSON の日時は ISO 8601（秒精度）のため、時刻は1秒以内の一致で見る
        XCTAssertEqual(exportedTrip.createdAt.timeIntervalSince1970,
                       storedTrip.createdAt.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(exportedTrip.updatedAt.timeIntervalSince1970,
                       storedTrip.updatedAt.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(exportedTrip.schemaVersion, storedTrip.schemaVersion)

        let exportedHit = try XCTUnwrap(document.hits.first)
        let storedHit = try XCTUnwrap(repository.hit(id: exportedHit.id))
        XCTAssertEqual(exportedHit.createdAt.timeIntervalSince1970,
                       storedHit.createdAt.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(exportedHit.updatedAt.timeIntervalSince1970,
                       storedHit.updatedAt.timeIntervalSince1970, accuracy: 1.0)

        // プリセット由来の判別が往復で失われない
        let exportedPreset = try XCTUnwrap(
            document.species.first { $0.id == presetSpecies[0].id })
        XCTAssertEqual(exportedPreset.regionPresetID, SpeciesPresets.japanRegionID)
        // 座標キーは引き続き存在しない
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("latitude"))
        XCTAssertFalse(text.contains("longitude"))
    }

    // MARK: - プランゲート

    func testCSVIsProOnlyGate() {
        XCTAssertFalse(FeatureGate.canExportCSV(plan: .free))
        XCTAssertFalse(FeatureGate.canExportCSV(plan: .standard))
        XCTAssertTrue(FeatureGate.canExportCSV(plan: .pro))
    }

    // MARK: - 共有レポート

    func testShareReportDataContents() throws {
        let (trip, _, place) = try seedTrip()
        let report = ShareReportData.make(
            trip: trip,
            hits: try repository.hits(tripID: trip.id),
            speciesName: { id in try? repository.speciesName(id: id) },
            placeName: place.name
        )
        XCTAssertEqual(report.totalCount, 2)
        XCTAssertEqual(report.keptCount, 1)
        XCTAssertEqual(report.releasedCount, 1)
        XCTAssertEqual(report.breakdown.count, 1)
        XCTAssertEqual(report.breakdown.first?.name, "サワラ")
        XCTAssertEqual(report.breakdown.first?.count, 2)
        XCTAssertEqual(report.placeName, "横浜, 本牧沖")
        XCTAssertFalse(report.dateText.isEmpty)
    }

    func testShareReportExcludesDeletedHits() throws {
        let (trip, _, _) = try seedTrip()
        let hits = try repository.hits(tripID: trip.id)
        _ = try repository.deleteHit(hitID: hits[0].id)
        let report = ShareReportData.make(
            trip: trip,
            hits: try repository.hits(tripID: trip.id),
            speciesName: { _ in "サワラ" },
            placeName: nil
        )
        XCTAssertEqual(report.totalCount, 1)
        XCTAssertNil(report.placeName)
    }
}

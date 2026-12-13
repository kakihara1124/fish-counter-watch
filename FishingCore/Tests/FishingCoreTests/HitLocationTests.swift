import XCTest
import SwiftData
@testable import FishingCore

/// タップごとのGPS記録（2026-12-14）のテスト。
///
/// 対象:
/// - リポジトリ: 座標つきヒットの永続化と、座標なしヒットとの混在
/// - 判定純粋関数 `HitCoordinateCapture`: 鮮度・精度のしきい値（境界含む）
/// - 同期 DTO: 座標の往復と、旧形式 JSON（座標キーなし）の後方互換
/// - 同期マージ: 座標つきスナップショットの受信側への適用
/// - 書き出し除外: CSV・JSON・共有レポートへ座標が入らないこと
///   （T-88/T-106 の方針をヒット座標にも拡張して固定する）
final class HitLocationTests: XCTestCase {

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

    /// 判別しやすい座標（他の値と衝突しない小数部を使う）。
    private let sampleCoordinate = GeoCoordinate(latitude: 35.9876, longitude: 139.9876)

    private func makeFix(
        age: TimeInterval,
        accuracy: Double = 20,
        coordinate: GeoCoordinate = GeoCoordinate(latitude: 35.9876, longitude: 139.9876),
        now: Date = Date(timeIntervalSince1970: 10_000)
    ) -> LocationFix {
        LocationFix(
            coordinate: coordinate,
            horizontalAccuracy: accuracy,
            capturedAt: now.addingTimeInterval(-age)
        )
    }

    // MARK: - 1. リポジトリ: 座標つきヒットの永続化・混在

    func testAddHitWithCoordinatePersistsAcrossContexts() throws {
        let container = try makeInMemoryContainer()
        let repo1 = TripRepository(context: ModelContext(container))
        let trip = try repo1.startTrip()
        let species = try repo1.addSpecies(name: "サワラ")

        let hit = try repo1.addHit(
            tripID: trip.id, speciesID: species.id,
            caughtAt: Date(timeIntervalSince1970: 100),
            coordinate: sampleCoordinate
        )
        XCTAssertEqual(hit.latitude, sampleCoordinate.latitude)
        XCTAssertEqual(hit.longitude, sampleCoordinate.longitude)

        // 別コンテキスト（再起動相当）で読み直しても座標が残る
        let repo2 = TripRepository(context: ModelContext(container))
        let stored = try XCTUnwrap(repo2.hit(id: hit.id))
        XCTAssertEqual(stored.latitude, sampleCoordinate.latitude)
        XCTAssertEqual(stored.longitude, sampleCoordinate.longitude)

        // 同期スナップショットにも座標が載る
        let dto = HitDTO(stored)
        XCTAssertEqual(dto.latitude, sampleCoordinate.latitude)
        XCTAssertEqual(dto.longitude, sampleCoordinate.longitude)
    }

    func testCoordinateAndCoordinatelessHitsCoexist() throws {
        let trip = try repository.startTrip()
        let species = try repository.addSpecies(name: "アジ")

        _ = try repository.addHit(
            tripID: trip.id, speciesID: species.id,
            caughtAt: Date(timeIntervalSince1970: 100),
            coordinate: sampleCoordinate
        )
        // リリースとしての +1 も座標を持てる
        _ = try repository.addHit(
            tripID: trip.id, speciesID: species.id,
            caughtAt: Date(timeIntervalSince1970: 200),
            isKept: false,
            coordinate: sampleCoordinate
        )
        // 既存の呼び出し（引数なし）は座標なしのまま
        _ = try repository.addHit(
            tripID: trip.id, speciesID: species.id,
            caughtAt: Date(timeIntervalSince1970: 300)
        )

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(hits.count, 3)
        XCTAssertEqual(hits[0].latitude, sampleCoordinate.latitude)
        XCTAssertEqual(hits[0].longitude, sampleCoordinate.longitude)
        XCTAssertEqual(hits[1].latitude, sampleCoordinate.latitude)
        XCTAssertFalse(hits[1].isKept)
        XCTAssertNil(hits[2].latitude)
        XCTAssertNil(hits[2].longitude)
    }

    // MARK: - 2. 判定純粋関数 HitCoordinateCapture

    /// 仕様値そのものをリテラルで固定する（レビュー小-1対応）。
    /// 境界テストは定数を参照して境界を作るため、定数値が仕様
    /// （鮮度120秒／精度100m）からずれても追随して通ってしまう。
    /// ここでリテラル assert し、定数の変更があれば検出できるようにする。
    func testSpecificationThresholdsAreFixedLiterals() {
        XCTAssertEqual(HitCoordinateCapture.maximumFixAge, 120)
        XCTAssertEqual(CoordinateCapture.maximumAcceptableAccuracy, 100)
    }

    func testFreshFixIsAttached() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(
            HitCoordinateCapture.coordinateToAttach(fix: makeFix(age: 0, now: now), at: now),
            sampleCoordinate
        )
        XCTAssertEqual(
            HitCoordinateCapture.coordinateToAttach(fix: makeFix(age: 60, now: now), at: now),
            sampleCoordinate
        )
    }

    func testFixAtMaximumAgeBoundaryIsAttached() {
        let now = Date(timeIntervalSince1970: 10_000)
        let fix = makeFix(age: HitCoordinateCapture.maximumFixAge, now: now)
        XCTAssertEqual(
            HitCoordinateCapture.coordinateToAttach(fix: fix, at: now),
            sampleCoordinate,
            "経過時間が上限ちょうどの fix は付ける（境界は含む）"
        )
    }

    func testStaleFixIsNotAttached() {
        let now = Date(timeIntervalSince1970: 10_000)
        let fix = makeFix(age: HitCoordinateCapture.maximumFixAge + 1, now: now)
        XCTAssertNil(HitCoordinateCapture.coordinateToAttach(fix: fix, at: now))
    }

    func testMissingFixIsNotAttached() {
        XCTAssertNil(
            HitCoordinateCapture.coordinateToAttach(
                fix: nil, at: Date(timeIntervalSince1970: 10_000))
        )
    }

    func testFutureFixIsNotAttached() {
        let now = Date(timeIntervalSince1970: 10_000)
        let fix = makeFix(age: -10, now: now)
        XCTAssertNil(
            HitCoordinateCapture.coordinateToAttach(fix: fix, at: now),
            "未来の fix（経過時間が負）は付けない"
        )
    }

    func testAccuracyBoundary() {
        let now = Date(timeIntervalSince1970: 10_000)
        // 精度が上限（100m）ちょうどは付ける
        XCTAssertEqual(
            HitCoordinateCapture.coordinateToAttach(
                fix: makeFix(age: 10, accuracy: CoordinateCapture.maximumAcceptableAccuracy, now: now),
                at: now),
            sampleCoordinate
        )
        // 上限を超える精度では付けない
        XCTAssertNil(
            HitCoordinateCapture.coordinateToAttach(
                fix: makeFix(age: 10, accuracy: CoordinateCapture.maximumAcceptableAccuracy + 0.1, now: now),
                at: now)
        )
        // 負の精度（無効な fix）では付けない
        XCTAssertNil(
            HitCoordinateCapture.coordinateToAttach(
                fix: makeFix(age: 10, accuracy: -1, now: now),
                at: now)
        )
    }

    func testDummyZeroCoordinateIsNotAttached() {
        let now = Date(timeIntervalSince1970: 10_000)
        let fix = makeFix(
            age: 10,
            coordinate: GeoCoordinate(latitude: 0, longitude: 0),
            now: now
        )
        XCTAssertNil(HitCoordinateCapture.coordinateToAttach(fix: fix, at: now))
    }

    // MARK: - 3. DTO: 往復と旧形式の後方互換

    private func makeHitDTO(
        id: UUID = UUID(),
        updatedAt: TimeInterval,
        latitude: Double?,
        longitude: Double?
    ) -> HitDTO {
        let date = Date(timeIntervalSince1970: updatedAt)
        return HitDTO(
            id: id,
            createdAt: date,
            updatedAt: date,
            isDeleted: false,
            schemaVersion: 1,
            tripID: UUID(),
            speciesID: UUID(),
            caughtAt: date,
            timeZoneID: "Asia/Tokyo",
            isKept: true,
            sizeCm: nil,
            origin: .watch,
            latitude: latitude,
            longitude: longitude
        )
    }

    func testHitDTORoundTripsCoordinates() throws {
        let dto = makeHitDTO(
            updatedAt: 100,
            latitude: sampleCoordinate.latitude,
            longitude: sampleCoordinate.longitude
        )
        let data = try JSONEncoder().encode(dto)
        let decoded = try JSONDecoder().decode(HitDTO.self, from: data)
        XCTAssertEqual(decoded, dto)
        XCTAssertEqual(decoded.latitude, sampleCoordinate.latitude)
        XCTAssertEqual(decoded.longitude, sampleCoordinate.longitude)
        // モデル化 → DTO に戻しても座標が一致する
        let model = dto.makeModel()
        XCTAssertEqual(model.latitude, sampleCoordinate.latitude)
        XCTAssertEqual(model.longitude, sampleCoordinate.longitude)
        XCTAssertEqual(HitDTO(model), dto)
    }

    func testHitDTODecodesLegacyJSONWithoutCoordinateKeys() throws {
        let dto = makeHitDTO(
            updatedAt: 100,
            latitude: sampleCoordinate.latitude,
            longitude: sampleCoordinate.longitude
        )
        let data = try JSONEncoder().encode(dto)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object["latitude"], "前提: 新形式にはキーが含まれる")
        XCTAssertNotNil(object["longitude"], "前提: 新形式にはキーが含まれる")
        object.removeValue(forKey: "latitude")
        object.removeValue(forKey: "longitude")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(HitDTO.self, from: legacyData)
        XCTAssertNil(decoded.latitude)
        XCTAssertNil(decoded.longitude)
        XCTAssertEqual(decoded.id, dto.id)
        XCTAssertEqual(decoded.tripID, dto.tripID)
    }

    // MARK: - 4. 同期マージ: 座標つきスナップショットの適用

    func testMergerAppliesHitCoordinatesOnInsertAndUpdate() throws {
        let hitID = UUID()
        let inserted = makeHitDTO(
            id: hitID, updatedAt: 100,
            latitude: sampleCoordinate.latitude,
            longitude: sampleCoordinate.longitude
        )
        XCTAssertEqual(try RecordMerger.apply(.hit(inserted), in: context), .inserted)
        var stored = try XCTUnwrap(repository.hit(id: hitID))
        XCTAssertEqual(stored.latitude, sampleCoordinate.latitude)
        XCTAssertEqual(stored.longitude, sampleCoordinate.longitude)

        // より新しいスナップショットでは座標も含めて更新される
        let moved = GeoCoordinate(latitude: 35.5, longitude: 139.5)
        let updated = makeHitDTO(
            id: hitID, updatedAt: 200,
            latitude: moved.latitude, longitude: moved.longitude
        )
        // tripID / speciesID は同一レコードとして揃える
        var updatedSameRecord = updated
        updatedSameRecord.tripID = inserted.tripID
        updatedSameRecord.speciesID = inserted.speciesID
        XCTAssertEqual(try RecordMerger.apply(.hit(updatedSameRecord), in: context), .updated)
        stored = try XCTUnwrap(repository.hit(id: hitID))
        XCTAssertEqual(stored.latitude, moved.latitude)
        XCTAssertEqual(stored.longitude, moved.longitude)
    }

    // MARK: - 5. 書き出し除外（CSV・JSON・共有レポート）

    func testExportsExcludeHitCoordinates() throws {
        let species = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip(
            kind: .boat,
            timeZoneID: "Asia/Tokyo",
            startedAt: Date(timeIntervalSince1970: 1_733_270_400),
            currentSpeciesID: species.id
        )
        _ = try repository.addHit(
            tripID: trip.id, speciesID: species.id,
            caughtAt: Date(timeIntervalSince1970: 1_733_270_460),
            coordinate: sampleCoordinate
        )
        let trips = try repository.allTrips()
        let hits = try repository.allValidHits()
        XCTAssertEqual(hits.first?.latitude, sampleCoordinate.latitude, "前提: ヒットは座標を持つ")

        // CSV
        let csv = DataExport.csv(
            trips: trips, hits: hits,
            speciesName: { id in try? repository.speciesName(id: id) },
            placeName: { _ in nil }
        )
        XCTAssertFalse(csv.contains("latitude"))
        XCTAssertFalse(csv.contains("longitude"))
        XCTAssertFalse(csv.contains("35.9876"))
        XCTAssertFalse(csv.contains("139.9876"))

        // JSON（全データ書き出し）
        let allSpecies = try context.fetch(FetchDescriptor<Species>())
        let data = try DataExport.jsonData(
            trips: trips, hits: hits, species: allSpecies, places: [],
            exportedAt: Date(timeIntervalSince1970: 1_733_280_000)
        )
        let jsonText = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(jsonText.contains("latitude"))
        XCTAssertFalse(jsonText.contains("longitude"))
        XCTAssertFalse(jsonText.contains("35.9876"))
        XCTAssertFalse(jsonText.contains("139.9876"))
        // 座標を除いてヒット自体は書き出される
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(DataExport.Document.self, from: data)
        XCTAssertEqual(document.hits.count, 1)

        // 共有レポート
        let report = ShareReportData.make(
            trip: trip, hits: hits,
            speciesName: { id in try? repository.speciesName(id: id) },
            placeName: nil
        )
        XCTAssertEqual(report.totalCount, 1)
        let reportText = String(describing: report)
        XCTAssertFalse(reportText.contains("35.9876"))
        XCTAssertFalse(reportText.contains("139.9876"))
    }
}

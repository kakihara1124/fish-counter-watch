import XCTest
import SwiftData
@testable import FishingCore

/// フィールドマスタ（実機フィードバック項目12）のテスト。
/// 魚種マスタ（Species）のテストと同じ観点で、CRUD・プリセット投入・
/// Trip への保存/付け替え・同期・全データ削除・書き出しを固定する。
final class FieldRepositoryTests: XCTestCase {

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

    // MARK: - プリセット定義

    func testFieldPresetsJapanHas4ItemsWithKindMapping() {
        XCTAssertEqual(FieldPresets.japanGroupID, "jp-fields")
        XCTAssertEqual(FieldPresets.japan.map(\.name), ["堤防", "船", "磯", "管理釣り場"])
        XCTAssertEqual(FieldPresets.japan.map(\.sortOrder), [0, 1, 2, 3])
        XCTAssertEqual(FieldPresets.japan.map(\.kind), [.shore, .boat, .shore, .pond])
        let made = FieldPresets.makeJapanFields()
        XCTAssertEqual(made.count, 4)
        XCTAssertTrue(made.allSatisfy { $0.presetID == "jp-fields" })
        XCTAssertEqual(made.map(\.kind), [.shore, .boat, .shore, .pond])
    }

    // MARK: - CRUD

    func testAddFieldReturnsExistingForDuplicateName() throws {
        let first = try repository.addField(name: "堤防")
        let second = try repository.addField(name: "堤防")
        XCTAssertEqual(first.id, second.id, "同名の有効な Field があれば新規作成せず既存を返す")
        XCTAssertEqual(try repository.fields().count, 1)
        XCTAssertNil(first.kind, "ユーザー追加の kind は nil")
        XCTAssertNil(first.presetID, "ユーザー追加の presetID は nil")
    }

    func testAddFieldAppendsSortOrderAndFieldsAreSorted() throws {
        let b = try repository.addField(name: "B場")
        let a = try repository.addField(name: "A場")
        XCTAssertEqual(b.sortOrder, 0)
        XCTAssertEqual(a.sortOrder, 1)
        XCTAssertEqual(try repository.fields().map(\.name), ["B場", "A場"],
                       "fields() は sortOrder 昇順")
        // kind を明示した追加もできる
        let pond = try repository.addField(name: "管釣り", kind: .pond)
        XCTAssertEqual(pond.kind, .pond)
    }

    func testAddFieldEmitsSyncPayload() throws {
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }
        let field = try repository.addField(name: "堤防")
        XCTAssertEqual(payloads, [.field(FieldDTO(field))])
        XCTAssertEqual(payloads.first?.recordID, field.id)
    }

    func testRenameFieldRejectsDuplicateName() throws {
        let shore = try repository.addField(name: "堤防")
        let boat = try repository.addField(name: "船")
        XCTAssertNil(try repository.renameField(id: boat.id, to: "堤防"),
                     "別の有効な Field と同名への改名は nil で拒否")
        XCTAssertEqual(try repository.fieldName(id: boat.id), "船", "拒否された改名は反映されない")
        // 自分自身の名前への改名と、空き名への改名は通る
        XCTAssertNotNil(try repository.renameField(id: shore.id, to: "堤防"))
        let renamed = try repository.renameField(id: boat.id, to: "船釣り")
        XCTAssertEqual(renamed?.name, "船釣り")
        XCTAssertEqual(try repository.fieldName(id: boat.id), "船釣り")
    }

    func testDeleteFieldIsLogicalAndNameStillResolves() throws {
        let field = try repository.addField(name: "磯")
        let deleted = try repository.deleteField(id: field.id)
        XCTAssertEqual(deleted?.isLogicallyDeleted, true)
        XCTAssertTrue(try repository.fields().isEmpty, "候補からは外れる")
        // 論理削除済みでも ID 引き・名前解決はできる（過去 Trip の表示用）
        XCTAssertEqual(try repository.field(id: field.id)?.name, "磯")
        XCTAssertEqual(try repository.fieldName(id: field.id), "磯")
        // 二重削除は nil
        XCTAssertNil(try repository.deleteField(id: field.id))
    }

    // MARK: - プリセット投入

    func testSeedFieldPresetsInsertsFourAndIsIdempotent() throws {
        let seeded = try repository.seedFieldPresets()
        XCTAssertEqual(seeded.count, 4)
        XCTAssertEqual(try repository.fields().map(\.name), ["堤防", "船", "磯", "管理釣り場"])
        XCTAssertEqual(try repository.fields().map(\.kind), [.shore, .boat, .shore, .pond])
        XCTAssertTrue(try repository.fields().allSatisfy { $0.presetID == "jp-fields" })
        // 再実行で増えない
        let second = try repository.seedFieldPresets()
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(try repository.fields().count, 4)
    }

    func testSeedFieldPresetsDoesNotReviveUserDeletedPreset() throws {
        let seeded = try repository.seedFieldPresets()
        let boat = try XCTUnwrap(seeded.first { $0.name == "船" })
        _ = try repository.deleteField(id: boat.id)
        let reseeded = try repository.seedFieldPresets()
        XCTAssertTrue(reseeded.isEmpty, "ユーザーが消したプリセットは復活しない")
        XCTAssertEqual(try repository.fields().count, 3)
        XCTAssertNil(try repository.fields().first { $0.name == "船" })
    }

    func testSeedFieldPresetsDoesNotDuplicateUserAddedSameName() throws {
        let custom = try repository.addField(name: "堤防")
        let seeded = try repository.seedFieldPresets()
        XCTAssertEqual(seeded.count, 3, "同名のユーザー追加がある分は投入しない")
        XCTAssertEqual(try repository.fields().count, 4)
        let shore = try XCTUnwrap(try repository.fields().first { $0.name == "堤防" })
        XCTAssertEqual(shore.id, custom.id, "既存のユーザー追加がそのまま使われる")
        XCTAssertNil(shore.presetID)
    }

    // MARK: - Trip への保存と付け替え

    func testStartTripStoresFieldID() throws {
        let field = try repository.addField(name: "堤防")
        let trip = try repository.startTrip(fieldID: field.id)
        XCTAssertEqual(trip.fieldID, field.id)
        XCTAssertEqual(try repository.trip(id: trip.id)?.fieldID, field.id)
        // 既存呼び出し（fieldID 省略）は nil のまま
        let plain = try repository.startTrip()
        XCTAssertNil(plain.fieldID)
    }

    func testSetTripFieldReassignsAndClears() throws {
        let shore = try repository.addField(name: "堤防")
        let boat = try repository.addField(name: "船")
        let trip = try repository.startTrip(fieldID: shore.id)

        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        let reassigned = try repository.setTripField(tripID: trip.id, fieldID: boat.id)
        XCTAssertEqual(reassigned?.fieldID, boat.id)
        XCTAssertEqual(try repository.trip(id: trip.id)?.fieldID, boat.id)
        // 付け替えは Trip スナップショットとして同期発火する
        XCTAssertEqual(payloads.count, 1)
        if case .trip(let dto) = payloads[0] {
            XCTAssertEqual(dto.fieldID, boat.id)
        } else {
            XCTFail("Trip ペイロードが発火すること: \(payloads)")
        }

        let cleared = try repository.setTripField(tripID: trip.id, fieldID: nil)
        XCTAssertNil(cleared?.fieldID)
        XCTAssertNil(try repository.trip(id: trip.id)?.fieldID)
    }

    // MARK: - 種別のフィールド追随（項目27）

    func testSetTripFieldFollowsFieldKind() throws {
        // プリセット: 堤防=.shore / 船=.boat / 管理釣り場=.pond
        let seeded = try repository.seedFieldPresets()
        let shore = try XCTUnwrap(seeded.first { $0.name == "堤防" })
        let boat = try XCTUnwrap(seeded.first { $0.name == "船" })
        let pond = try XCTUnwrap(seeded.first { $0.name == "管理釣り場" })

        // 開始時は kind を明示（既定 .boat）。フィールド付け替えで追随する。
        let trip = try repository.startTrip(kind: .boat, fieldID: shore.id)
        XCTAssertEqual(trip.kind, .boat, "startTrip 自体は kind を変えない（開始時の追随は Watch 側の責務）")

        let toPond = try repository.setTripField(tripID: trip.id, fieldID: pond.id)
        XCTAssertEqual(toPond?.kind, .pond, "kind 付きフィールドへの付け替えで trip.kind が追随する")
        XCTAssertEqual(try repository.trip(id: trip.id)?.kind, .pond)

        let toBoat = try repository.setTripField(tripID: trip.id, fieldID: boat.id)
        XCTAssertEqual(toBoat?.kind, .boat)
        XCTAssertEqual(try repository.trip(id: trip.id)?.kind, .boat)

        // 同期ペイロードにも追随後の kind が載ること
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }
        _ = try repository.setTripField(tripID: trip.id, fieldID: pond.id)
        XCTAssertEqual(payloads.count, 1)
        if case .trip(let dto) = payloads[0] {
            XCTAssertEqual(dto.kind, .pond)
            XCTAssertEqual(dto.fieldID, pond.id)
        } else {
            XCTFail("Trip ペイロードが発火すること: \(payloads)")
        }
    }

    func testSetTripFieldWithoutKindDoesNotChangeTripKind() throws {
        let seeded = try repository.seedFieldPresets()
        let boat = try XCTUnwrap(seeded.first { $0.name == "船" })
        let custom = try repository.addField(name: "マイ釣り場") // kind = nil
        XCTAssertNil(custom.kind)

        let trip = try repository.startTrip(kind: .boat, fieldID: boat.id)
        XCTAssertEqual(trip.kind, .boat)

        // kind なしフィールドへの付け替えでは kind は変わらない
        let reassigned = try repository.setTripField(tripID: trip.id, fieldID: custom.id)
        XCTAssertEqual(reassigned?.fieldID, custom.id)
        XCTAssertEqual(reassigned?.kind, .boat, "kind なしフィールドでは trip.kind を変更しない")
        XCTAssertEqual(try repository.trip(id: trip.id)?.kind, .boat)

        // 未設定化（nil）でも kind は変わらない
        let cleared = try repository.setTripField(tripID: trip.id, fieldID: nil)
        XCTAssertNil(cleared?.fieldID)
        XCTAssertEqual(cleared?.kind, .boat, "未設定化では trip.kind を変更しない")
        XCTAssertEqual(try repository.trip(id: trip.id)?.kind, .boat)
    }

    // MARK: - 全データ削除

    func testDeleteAllUserDataIncludesFields() throws {
        _ = try repository.seedFieldPresets()
        _ = try repository.addField(name: "カスタム場")
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        let result = try repository.deleteAllUserData()
        XCTAssertEqual(result.fieldCount, 5)
        XCTAssertTrue(try repository.fields().isEmpty)
        // 削除スナップショットが Field 分も発火する（Watch 伝播の前提）
        let deletedFieldIDs = payloads.compactMap { payload -> UUID? in
            if case .field(let dto) = payload, dto.isLogicallyDeleted { return dto.id }
            return nil
        }
        XCTAssertEqual(deletedFieldIDs.count, 5)
        // 論理削除のため名前解決は残る
        let anyField = try XCTUnwrap(try context.fetch(FetchDescriptor<Field>()).first)
        XCTAssertEqual(try repository.fieldName(id: anyField.id), anyField.name)
    }
}

// MARK: - 同期（DTO / Merger）

final class FieldSyncTests: XCTestCase {

    private var context: ModelContext!

    override func setUpWithError() throws {
        context = try makeInMemoryContext()
    }

    override func tearDown() {
        context = nil
    }

    private func makeFieldDTO(
        id: UUID = UUID(),
        updatedAt: TimeInterval,
        name: String = "堤防",
        isDeleted: Bool = false,
        kind: TripKind? = .shore
    ) -> FieldDTO {
        let date = Date(timeIntervalSince1970: updatedAt)
        return FieldDTO(
            id: id, createdAt: date, updatedAt: date, isDeleted: isDeleted,
            schemaVersion: 1, name: name, sortOrder: 0,
            presetID: "jp-fields", kind: kind
        )
    }

    func testFieldDTORoundTrip() throws {
        let field = Field(name: "管理釣り場", sortOrder: 3, presetID: "jp-fields", kind: .pond)
        let dto = FieldDTO(field)
        let data = try JSONEncoder().encode(dto)
        let decoded = try JSONDecoder().decode(FieldDTO.self, from: data)
        XCTAssertEqual(decoded, dto)
        XCTAssertEqual(FieldDTO(dto.makeModel()), dto)
        // kind が nil のユーザー追加フィールドも往復する
        let custom = FieldDTO(Field(name: "マイ釣り場"))
        let customData = try JSONEncoder().encode(custom)
        XCTAssertEqual(try JSONDecoder().decode(FieldDTO.self, from: customData), custom)
        XCTAssertNil(custom.kind)
    }

    func testFieldPayloadAccessors() {
        let dto = makeFieldDTO(updatedAt: 100)
        let payload = SyncPayload.field(dto)
        XCTAssertEqual(payload.recordID, dto.id)
        XCTAssertEqual(payload.recordUpdatedAt, Date(timeIntervalSince1970: 100))
        XCTAssertFalse(payload.isLogicallyDeleted)
    }

    func testMergerAppliesFieldInsertUpdateAndStale() throws {
        let fieldID = UUID()
        let v1 = makeFieldDTO(id: fieldID, updatedAt: 100, name: "堤防")
        XCTAssertEqual(try RecordMerger.apply(.field(v1), in: context), .inserted)
        XCTAssertEqual(try RecordMerger.apply(.field(v1), in: context), .ignoredDuplicate)

        var renamed = v1
        renamed.name = "堤防（東）"
        renamed.updatedAt = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(try RecordMerger.apply(.field(renamed), in: context), .updated)

        let stale = makeFieldDTO(id: fieldID, updatedAt: 50, name: "旧名")
        XCTAssertEqual(try RecordMerger.apply(.field(stale), in: context), .ignoredStale)

        let descriptor = FetchDescriptor<Field>(predicate: #Predicate { $0.id == fieldID })
        let stored = try XCTUnwrap(context.fetch(descriptor).first)
        XCTAssertEqual(stored.name, "堤防（東）")
        XCTAssertEqual(stored.kind, .shore)
        XCTAssertEqual(stored.presetID, "jp-fields")
    }

    func testMergerAppliesFieldDeletion() throws {
        let fieldID = UUID()
        try RecordMerger.apply(.field(makeFieldDTO(id: fieldID, updatedAt: 100)), in: context)
        let delete = makeFieldDTO(id: fieldID, updatedAt: 300, isDeleted: true)
        XCTAssertEqual(try RecordMerger.apply(.field(delete), in: context), .updated)
        let descriptor = FetchDescriptor<Field>(predicate: #Predicate { $0.id == fieldID })
        XCTAssertEqual(try context.fetch(descriptor).first?.isLogicallyDeleted, true)
    }

    func testTripDTOFieldIDRoundTrip() throws {
        let fieldID = UUID()
        let trip = Trip(
            startedAt: Date(timeIntervalSince1970: 1_000),
            timeZoneID: "Asia/Tokyo",
            kind: .shore,
            fieldID: fieldID
        )
        let dto = TripDTO(trip)
        XCTAssertEqual(dto.fieldID, fieldID)
        let data = try JSONEncoder().encode(dto)
        let decoded = try JSONDecoder().decode(TripDTO.self, from: data)
        XCTAssertEqual(decoded, dto)
        XCTAssertEqual(decoded.makeModel().fieldID, fieldID)
        XCTAssertEqual(TripDTO(dto.makeModel()), dto)
    }

    func testTripDTODecodesLegacyJSONWithoutFieldIDKey() throws {
        // fieldID 追加前の TripDTO JSON（キー自体が無い）を decode できること。
        // Optional は合成 Codable の decodeIfPresent で nil になる前提を固定する。
        let dto = makeTripDTOForLegacyTest()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(dto)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object["fieldID"], "前提: エンコード結果には fieldID キーがある")
        object.removeValue(forKey: "fieldID")
        let legacyData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let decoded = try JSONDecoder().decode(TripDTO.self, from: legacyData)
        XCTAssertNil(decoded.fieldID)
        XCTAssertEqual(decoded.id, dto.id)
    }

    private func makeTripDTOForLegacyTest() -> TripDTO {
        let date = Date(timeIntervalSince1970: 100)
        return TripDTO(
            id: UUID(), createdAt: date, updatedAt: date, isDeleted: false,
            schemaVersion: 1, startedAt: date, endedAt: nil,
            timeZoneID: "Asia/Tokyo", state: .active, kind: .boat,
            latitude: nil, longitude: nil, placeID: nil, keepLimit: nil,
            memo: "", tideSnapshot: nil, fieldID: UUID()
        )
    }
}

// MARK: - 書き出し（DataExport）

final class FieldExportTests: XCTestCase {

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

    func testCSVIncludesFieldColumn() throws {
        let field = try repository.addField(name: "堤防")
        let sawara = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip(
            timeZoneID: "Asia/Tokyo",
            startedAt: Date(timeIntervalSince1970: 1_733_270_400),
            currentSpeciesID: sawara.id,
            fieldID: field.id
        )
        try repository.addHit(tripID: trip.id, speciesID: sawara.id,
                              caughtAt: Date(timeIntervalSince1970: 1_733_270_460))
        let csv = DataExport.csv(
            trips: try repository.allTrips(),
            hits: try repository.allValidHits(),
            speciesName: { id in try? repository.speciesName(id: id) },
            placeName: { _ in nil },
            fieldName: { id in try? repository.fieldName(id: id) }
        )
        XCTAssertTrue(csv.hasPrefix(DataExport.csvHeader))
        XCTAssertTrue(DataExport.csvHeader.contains("フィールド"))
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 2)
        let columns = lines[1].components(separatedBy: ",")
        XCTAssertEqual(columns.count, 12)
        XCTAssertEqual(columns[6], "堤防", "フィールド列（7列目）にフィールド名が入る")
    }

    func testJSONIncludesFieldsAndTripFieldReference() throws {
        let seeded = try repository.seedFieldPresets()
        let boat = try XCTUnwrap(seeded.first { $0.name == "船" })
        let trip = try repository.startTrip(fieldID: boat.id)
        let allFields = try context.fetch(FetchDescriptor<Field>())
        let data = try DataExport.jsonData(
            trips: try repository.allTrips(),
            hits: [],
            species: [],
            places: [],
            fields: allFields
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(DataExport.Document.self, from: data)
        XCTAssertEqual(document.fields.count, 4)
        let exportedBoat = try XCTUnwrap(document.fields.first { $0.id == boat.id })
        XCTAssertEqual(exportedBoat.name, "船")
        XCTAssertEqual(exportedBoat.presetID, "jp-fields")
        XCTAssertEqual(exportedBoat.kind, .boat)
        // Trip 側は ID と解決名の両方を持ち、fields と突合して復元できる
        let exportedTrip = try XCTUnwrap(document.trips.first { $0.id == trip.id })
        XCTAssertEqual(exportedTrip.fieldID, boat.id)
        XCTAssertEqual(exportedTrip.fieldName, "船")
    }
}

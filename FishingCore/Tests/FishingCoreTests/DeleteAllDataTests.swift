import XCTest
import SwiftData
@testable import FishingCore

/// 全データ削除（`TripRepository.deleteAllUserData`）のテスト。
/// - 利用者データ（釣行・ヒット・場所・魚種）が全て論理削除されること
/// - 削除スナップショットが全レコード分、同期層へ発火すること（Watch 伝播の前提）
/// - 進行中釣行が残らないこと、再起動（新コンテキスト）後も整合すること
/// - 初回起動日（FirstLaunchStore）は消えないこと
final class DeleteAllDataTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var repository: TripRepository!

    override func setUpWithError() throws {
        container = try makeInMemoryContainer()
        context = ModelContext(container)
        repository = TripRepository(context: context)
    }

    override func tearDown() {
        container = nil
        context = nil
        repository = nil
    }

    private func seedData() throws -> (trip: Trip, species: Species, place: Place) {
        let species = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip(currentSpeciesID: species.id)
        try repository.addHit(tripID: trip.id, speciesID: species.id,
                              caughtAt: Date(timeIntervalSince1970: 1_000))
        try repository.addHit(tripID: trip.id, speciesID: species.id,
                              caughtAt: Date(timeIntervalSince1970: 1_100))
        let place = try repository.createPlace(name: "横浜沖")
        _ = try repository.assignPlace(placeID: place.id, toTrip: trip.id)
        return (trip, species, place)
    }

    func testDeleteAllLogicallyDeletesEverythingAndReturnsCounts() throws {
        _ = try seedData()
        let result = try repository.deleteAllUserData()
        XCTAssertEqual(result.tripCount, 1)
        XCTAssertEqual(result.hitCount, 2)
        XCTAssertEqual(result.placeCount, 1)
        XCTAssertEqual(result.speciesCount, 1)

        XCTAssertTrue(try repository.allTrips().isEmpty)
        XCTAssertTrue(try repository.allValidHits().isEmpty)
        XCTAssertTrue(try repository.places().isEmpty)
        XCTAssertTrue(try repository.speciesCandidates().isEmpty)
        // 物理削除はしていない（論理削除で残る）
        XCTAssertEqual(try repository.allTrips(includeDeleted: true).count, 1)
    }

    func testDeleteAllClearsActiveTrip() throws {
        _ = try seedData()
        XCTAssertNotNil(try repository.activeTrip())
        _ = try repository.deleteAllUserData()
        XCTAssertNil(try repository.activeTrip())
    }

    func testDeleteAllEmitsDeletionSnapshotForEveryRecord() throws {
        let seeded = try seedData()
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        _ = try repository.deleteAllUserData()

        var deletedTripIDs: [UUID] = []
        var deletedHitCount = 0
        var deletedPlaceIDs: [UUID] = []
        var deletedSpeciesIDs: [UUID] = []
        var epochCount = 0
        for payload in payloads {
            switch payload {
            case .trip(let dto) where dto.isLogicallyDeleted:
                deletedTripIDs.append(dto.id)
            case .hit(let dto) where dto.isLogicallyDeleted:
                deletedHitCount += 1
            case .place(let dto) where dto.isLogicallyDeleted:
                deletedPlaceIDs.append(dto.id)
            case .species(let dto) where dto.isLogicallyDeleted:
                deletedSpeciesIDs.append(dto.id)
            case .deletionEpoch:
                // 削除世代の発火（重大-2 対応）は1回だけ許容する。
                epochCount += 1
            default:
                XCTFail("削除以外のペイロードが発火した: \(payload)")
            }
        }
        XCTAssertEqual(deletedTripIDs, [seeded.trip.id])
        XCTAssertEqual(deletedHitCount, 2)
        XCTAssertEqual(deletedPlaceIDs, [seeded.place.id])
        XCTAssertEqual(deletedSpeciesIDs, [seeded.species.id])
        XCTAssertEqual(epochCount, 1)
    }

    func testReseedPrefersPresetOriginOverSameNameCustomSpecies() throws {
        // 同名のカスタム魚種（論理削除済み）が存在しても、reseed は
        // プリセット由来の方を復活させる（レビュー 小-2）。
        let presets = try repository.seedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        let presetSawara = try XCTUnwrap(presets.first { $0.name == "サワラ" })
        // プリセット投入後に同名カスタムは作れない（名前一意性）ため、
        // カスタム側を先に用意した状態を再現する: プリセットを削除し、
        // 同名をカスタムとして追加し直してから全削除する。
        _ = try repository.deleteSpecies(id: presetSawara.id)
        let custom = try repository.addSpecies(name: "サワラ")
        XCTAssertNil(custom.regionPresetID)
        XCTAssertNotEqual(custom.id, presetSawara.id)

        _ = try repository.deleteAllUserData()
        let reseeded = try repository.reseedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        let revivedSawara = try XCTUnwrap(reseeded.first { $0.name == "サワラ" })
        XCTAssertEqual(revivedSawara.id, presetSawara.id)
        XCTAssertEqual(revivedSawara.regionPresetID, SpeciesPresets.japanRegionID)
    }

    func testDeleteAllPersistsAcrossNewContext() throws {
        _ = try seedData()
        _ = try repository.deleteAllUserData()
        // アプリ再起動相当: 同じコンテナから新しいコンテキスト＋リポジトリを作る
        let reopened = TripRepository(context: ModelContext(container))
        XCTAssertNil(try reopened.activeTrip())
        XCTAssertTrue(try reopened.allTrips().isEmpty)
        XCTAssertTrue(try reopened.allValidHits().isEmpty)
    }

    func testDeleteAllIsIdempotentAndPresetsCanBeReseeded() throws {
        _ = try seedData()
        _ = try repository.deleteAllUserData()
        let second = try repository.deleteAllUserData()
        XCTAssertEqual(second.tripCount, 0)
        XCTAssertEqual(second.hitCount, 0)
        // 削除後に候補が空で詰まらないこと: プリセット再投入が効く
        let seeded = try repository.seedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        XCTAssertFalse(seeded.isEmpty)
        XCTAssertEqual(try repository.speciesCandidates().count, seeded.count)
    }

    func testReseedRevivesDeletedPresetsButNotCustomSpecies() throws {
        let presets = try repository.seedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        let custom = try repository.addSpecies(name: "カスタム魚種")
        _ = try repository.deleteAllUserData()
        XCTAssertTrue(try repository.speciesCandidates().isEmpty)

        let reseeded = try repository.reseedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        // プリセットは全種が候補に戻り、カスタム魚種は復活しない
        XCTAssertEqual(try repository.speciesCandidates().count, presets.count)
        XCTAssertEqual(Set(reseeded.map(\.id)), Set(presets.map(\.id)))
        XCTAssertNil(try repository.speciesCandidates().first { $0.id == custom.id })
        // 2回呼んでも重複しない
        let again = try repository.reseedSpeciesPresets(
            SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID
        )
        XCTAssertTrue(again.isEmpty)
        XCTAssertEqual(try repository.speciesCandidates().count, presets.count)
    }

    func testDeleteAllDoesNotTouchFirstLaunchDate() throws {
        // 初回起動日は別ストア（UserDefaults/KVS）管理で、リポジトリ削除の対象外。
        // フェイクストアで「削除 API を呼んでも値が残る」ことを固定する。
        let local = FakeDateStore()
        let store = FirstLaunchStore(local: local, cloud: nil)
        let firstLaunch = Date(timeIntervalSince1970: 500_000)
        local.setDate(firstLaunch, forKey: FirstLaunchStore.key)

        _ = try seedData()
        _ = try repository.deleteAllUserData()

        XCTAssertEqual(store.resolveFirstLaunchDate(now: Date()), firstLaunch)
    }
}

/// テスト用の日付ストアフェイク。
private final class FakeDateStore: KeyValueDateStoring {
    private var values: [String: Date] = [:]
    func date(forKey key: String) -> Date? { values[key] }
    func setDate(_ date: Date?, forKey key: String) { values[key] = date }
}

import XCTest
import SwiftData
@testable import FishingCore

final class TripRepositoryTests: XCTestCase {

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

    // MARK: - 釣行の開始・復元・終了

    func testStartTripIsRestoredAsActiveTrip() throws {
        let trip = try repository.startTrip(kind: .boat, keepLimit: 10)
        let restored = try repository.activeTrip()
        XCTAssertEqual(restored?.id, trip.id)
        XCTAssertEqual(restored?.state, .active)
        XCTAssertEqual(restored?.keepLimit, 10)
    }

    func testFinishTripClearsActiveTrip() throws {
        let trip = try repository.startTrip()
        let finished = try repository.finishTrip(tripID: trip.id)
        XCTAssertEqual(finished?.state, .finished)
        XCTAssertNotNil(finished?.endedAt)
        XCTAssertNil(try repository.activeTrip())
    }

    func testDeleteTripIsLogical() throws {
        let trip = try repository.startTrip()
        try repository.deleteTrip(tripID: trip.id)
        XCTAssertNil(try repository.activeTrip())
        XCTAssertEqual(try repository.allTrips().count, 0)
        let includingDeleted = try repository.allTrips(includeDeleted: true)
        XCTAssertEqual(includingDeleted.count, 1)
        XCTAssertTrue(includingDeleted[0].isDeleted)
    }

    // MARK: - +1 / Undo / リリース

    func testAddHitCountsAndCurrentSpecies() throws {
        let trip = try repository.startTrip()
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")

        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))
        try repository.addHit(tripID: trip.id, speciesID: aji.id, caughtAt: Date(timeIntervalSince1970: 300))

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 3)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: sawara.id), 2)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: aji.id), 1)
        // 現在魚種は最後のヒット（アジ）から復元される
        XCTAssertEqual(try repository.currentSpeciesID(forTrip: trip.id), aji.id)
    }

    func testUndoLogicallyDeletesLastHit() throws {
        let trip = try repository.startTrip()
        let sawara = try repository.addSpecies(name: "サワラ")
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        let second = try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))

        let undone = try repository.undoLastHit(tripID: trip.id)
        XCTAssertEqual(undone?.id, second.id)
        XCTAssertEqual(undone?.isDeleted, true)

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(hits.count, 2, "物理削除はされずレコードは残る")
        XCTAssertEqual(CatchStats.totalCount(hits), 1, "有効な総数は1になる")

        // 連続 Undo で全件遡れる
        let undone2 = try repository.undoLastHit(tripID: trip.id)
        XCTAssertNotNil(undone2)
        XCTAssertNil(try repository.undoLastHit(tripID: trip.id))
    }

    func testReleaseToggleKeepsTotalChangesKept() throws {
        let trip = try repository.startTrip(keepLimit: 1)
        let sawara = try repository.addSpecies(name: "サワラ")
        let hit = try repository.addHit(tripID: trip.id, speciesID: sawara.id)

        try repository.setHitKept(hitID: hit.id, isKept: false)
        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 1, "総数は変わらない")
        XCTAssertEqual(CatchStats.keptCount(hits), 0, "キープ数だけ減る")
        XCTAssertEqual(KeepLimit.status(keptCount: CatchStats.keptCount(hits), limit: trip.keepLimit), .under)

        try repository.setHitKept(hitID: hit.id, isKept: true)
        let hits2 = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.keptCount(hits2), 1)
    }

    // MARK: - 魚種マスタ

    func testAddSpeciesDeduplicatesByName() throws {
        let first = try repository.addSpecies(name: "タイ")
        let second = try repository.addSpecies(name: "タイ")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(try repository.speciesCandidates().count, 1)
    }

    func testRenameSpeciesAppliesToHistoryByID() throws {
        let species = try repository.addSpecies(name: "タイ")
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: species.id)

        try repository.renameSpecies(id: species.id, to: "マダイ")
        // Hit は ID 参照のため、名前解決は新しい名前を返す（過去記録にも反映）
        XCTAssertEqual(try repository.speciesName(id: species.id), "マダイ")
    }

    func testDeleteSpeciesLeavesCandidatesButNameStillResolves() throws {
        let species = try repository.addSpecies(name: "タイ")
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: species.id)

        try repository.deleteSpecies(id: species.id)
        XCTAssertEqual(try repository.speciesCandidates().count, 0, "候補からは外れる")
        XCTAssertEqual(try repository.speciesName(id: species.id), "タイ", "履歴表示の名前は解決できる")
    }

    func testSeedPresetsIsIdempotentAndDoesNotResurrectDeleted() throws {
        let inserted = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(inserted.count, 18)
        XCTAssertEqual(try repository.speciesCandidates().count, 18)

        // 2回目は重複投入しない
        let second = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(second.count, 0)

        // ユーザーが消した魚種は再投入で復活しない
        let sawara = try repository.speciesCandidates().first { $0.name == "サワラ" }
        let sawaraID = try XCTUnwrap(sawara).id
        try repository.deleteSpecies(id: sawaraID)
        let third = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(third.count, 0)
        XCTAssertEqual(try repository.speciesCandidates().count, 17)
    }

    // MARK: - 場所の後付け

    func testAssignPlace() throws {
        let trip = try repository.startTrip(latitude: 35.0, longitude: 139.0)
        let place = try repository.createPlace(name: "博多湾", latitude: trip.latitude, longitude: trip.longitude)
        try repository.assignPlace(placeID: place.id, toTrip: trip.id)
        XCTAssertEqual(try repository.trip(id: trip.id)?.placeID, place.id)

        try repository.assignPlace(placeID: nil, toTrip: trip.id)
        XCTAssertNil(try repository.trip(id: trip.id)?.placeID)
    }

    // MARK: - 同期イベントの発火

    func testRepositoryEmitsSyncPayloads() throws {
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        let trip = try repository.startTrip()
        let species = try repository.addSpecies(name: "サワラ")
        let hit = try repository.addHit(tripID: trip.id, speciesID: species.id)
        try repository.setHitKept(hitID: hit.id, isKept: false)
        try repository.undoLastHit(tripID: trip.id)
        try repository.finishTrip(tripID: trip.id)

        // startTrip(trip) / addSpecies(species) / addHit(hit) / setKept(hit) / undo(hit) / finish(trip)
        XCTAssertEqual(payloads.count, 6)
        XCTAssertEqual(payloads[0].recordID, trip.id)
        XCTAssertEqual(payloads[1].recordID, species.id)
        XCTAssertEqual(payloads[2].recordID, hit.id)
        XCTAssertEqual(payloads[3].recordID, hit.id)
        XCTAssertEqual(payloads[4].recordID, hit.id)
        XCTAssertTrue(payloads[4].isDeleted, "Undo は論理削除済みスナップショットとして流れる")
        XCTAssertEqual(payloads[5].recordID, trip.id)
    }
}

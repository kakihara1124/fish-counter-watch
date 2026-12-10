import XCTest
import SwiftData
@testable import FishingCore

/// W0 コンプリケーションの表示値決定（`ComplicationDisplay`）のテスト。
/// 釣行中／釣行なし／データなし／削除済み・孤児データ除外を固定する。
final class ComplicationDisplayTests: XCTestCase {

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

    private func nameResolver() -> (UUID) -> String? {
        let repo = repository!
        return { id in try? repo.speciesName(id: id) }
    }

    func testActiveTripShowsCurrentSpeciesCountAndTotal() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")
        let trip = try repository.startTrip(currentSpeciesID: sawara.id)
        let base = Date(timeIntervalSince1970: 1_000)
        for i in 0..<3 {
            try repository.addHit(tripID: trip.id, speciesID: sawara.id,
                                  caughtAt: base.addingTimeInterval(Double(i)))
        }
        try repository.addHit(tripID: trip.id, speciesID: aji.id,
                              caughtAt: base.addingTimeInterval(10))
        // 現在魚種はサワラに戻す（addHit は +1 した魚種へ現在魚種を移すため）
        _ = try repository.setCurrentSpecies(tripID: trip.id, speciesID: sawara.id)

        let data = ComplicationDisplay.make(
            activeTrip: trip,
            activeHits: try repository.hits(tripID: trip.id),
            lastFinishedTrip: nil, lastFinishedHits: [],
            speciesName: nameResolver()
        )
        XCTAssertEqual(data.kind, .active)
        XCTAssertEqual(data.speciesName, "サワラ")
        XCTAssertEqual(data.currentCount, 3)
        XCTAssertEqual(data.totalCount, 4)
    }

    func testActiveTripWithoutHitsShowsZeroForSelectedSpecies() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip(currentSpeciesID: sawara.id)
        let data = ComplicationDisplay.make(
            activeTrip: trip, activeHits: [],
            lastFinishedTrip: nil, lastFinishedHits: [],
            speciesName: nameResolver()
        )
        XCTAssertEqual(data.kind, .active)
        XCTAssertEqual(data.speciesName, "サワラ")
        XCTAssertEqual(data.currentCount, 0)
        XCTAssertEqual(data.totalCount, 0)
    }

    func testNoActiveTripShowsLastFinishedTripTopSpecies() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")
        let trip = try repository.startTrip()
        let base = Date(timeIntervalSince1970: 2_000)
        try repository.addHit(tripID: trip.id, speciesID: aji.id, caughtAt: base)
        try repository.addHit(tripID: trip.id, speciesID: sawara.id,
                              caughtAt: base.addingTimeInterval(1))
        try repository.addHit(tripID: trip.id, speciesID: sawara.id,
                              caughtAt: base.addingTimeInterval(2))
        _ = try repository.finishTrip(tripID: trip.id)

        let data = ComplicationDisplay.make(
            activeTrip: nil, activeHits: [],
            lastFinishedTrip: trip,
            lastFinishedHits: try repository.hits(tripID: trip.id),
            speciesName: nameResolver()
        )
        XCTAssertEqual(data.kind, .lastTrip)
        XCTAssertEqual(data.speciesName, "サワラ")
        XCTAssertEqual(data.currentCount, 2)
        XCTAssertEqual(data.totalCount, 3)
    }

    func testNoTripsShowsEmptyFallback() {
        let data = ComplicationDisplay.make(
            activeTrip: nil, activeHits: [],
            lastFinishedTrip: nil, lastFinishedHits: [],
            speciesName: { _ in nil }
        )
        XCTAssertEqual(data, .fallback)
        XCTAssertEqual(data.kind, .empty)
        XCTAssertEqual(data.currentCount, 0)
        XCTAssertEqual(data.totalCount, 0)
    }

    func testDeletedAndOrphanHitsAreExcluded() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip(currentSpeciesID: sawara.id)
        let base = Date(timeIntervalSince1970: 3_000)
        let hit = try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: base)
        try repository.addHit(tripID: trip.id, speciesID: sawara.id,
                              caughtAt: base.addingTimeInterval(1))
        _ = try repository.deleteHit(hitID: hit.id)
        // 孤児 Hit（別 Trip の ID を持つ）を混ぜても数えない
        let orphan = makeHit(tripID: UUID(), speciesID: sawara.id, at: 3_002)
        let hits = try repository.hits(tripID: trip.id) + [orphan]

        let data = ComplicationDisplay.make(
            activeTrip: trip, activeHits: hits,
            lastFinishedTrip: nil, lastFinishedHits: [],
            speciesName: nameResolver()
        )
        XCTAssertEqual(data.totalCount, 1)
        XCTAssertEqual(data.currentCount, 1)
    }

    func testSnapshotCodableRoundTrip() throws {
        let original = ComplicationDisplayData(
            kind: .active, speciesName: "サワラ", currentCount: 5, totalCount: 8
        )
        let data = try XCTUnwrap(original.encodedData())
        XCTAssertEqual(ComplicationDisplayData.decoded(from: data), original)
        XCTAssertNil(ComplicationDisplayData.decoded(from: Data("not json".utf8)))
    }
}

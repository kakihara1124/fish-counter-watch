import XCTest
import SwiftData
@testable import FishingCore

// MARK: - DTO ファクトリ

private func makeHitDTO(
    id: UUID = UUID(),
    tripID: UUID,
    speciesID: UUID,
    updatedAt: TimeInterval,
    isDeleted: Bool = false,
    isKept: Bool = true,
    sizeCm: Double? = nil,
    origin: HitOrigin = .watch
) -> HitDTO {
    let date = Date(timeIntervalSince1970: updatedAt)
    return HitDTO(
        id: id,
        createdAt: date,
        updatedAt: date,
        isDeleted: isDeleted,
        schemaVersion: 1,
        tripID: tripID,
        speciesID: speciesID,
        caughtAt: date,
        timeZoneID: "Asia/Tokyo",
        isKept: isKept,
        sizeCm: sizeCm,
        origin: origin
    )
}

private func makeTripDTO(
    id: UUID = UUID(),
    updatedAt: TimeInterval,
    state: TripState = .active,
    endedAt: Date? = nil
) -> TripDTO {
    let date = Date(timeIntervalSince1970: updatedAt)
    return TripDTO(
        id: id,
        createdAt: date,
        updatedAt: date,
        isDeleted: false,
        schemaVersion: 1,
        startedAt: date,
        endedAt: endedAt,
        timeZoneID: "Asia/Tokyo",
        state: state,
        kind: .boat,
        latitude: nil,
        longitude: nil,
        placeID: nil,
        keepLimit: nil,
        memo: "",
        tideSnapshot: nil
    )
}

private func fetchHitDTO(id: UUID, in context: ModelContext) throws -> HitDTO? {
    let descriptor = FetchDescriptor<Hit>(predicate: #Predicate { $0.id == id })
    return try context.fetch(descriptor).first.map(HitDTO.init)
}

private func fetchTrip(id: UUID, in context: ModelContext) throws -> Trip? {
    let descriptor = FetchDescriptor<Trip>(predicate: #Predicate { $0.id == id })
    return try context.fetch(descriptor).first
}

// MARK: - DTO 変換

final class DTOConversionTests: XCTestCase {

    func testTripDTORoundTrip() throws {
        let trip = Trip(
            startedAt: Date(timeIntervalSince1970: 1_000),
            timeZoneID: "Asia/Tokyo",
            kind: .shore,
            keepLimit: 5,
            latitude: 35.0,
            longitude: 139.0
        )
        trip.memo = "メモ"
        trip.tideSnapshot = TideSnapshot(stationID: "TK", highTide1: Date(timeIntervalSince1970: 2_000), moonAge: 12.3, tideName: "大潮")

        let dto = TripDTO(trip)
        // JSON を往復しても一致する（WatchConnectivity 送信形式の前提）
        let data = try JSONEncoder().encode(dto)
        let decoded = try JSONDecoder().decode(TripDTO.self, from: data)
        XCTAssertEqual(decoded, dto)
        // モデル化 → DTO に戻しても一致する
        XCTAssertEqual(TripDTO(dto.makeModel()), dto)
    }

    func testSyncEventJSONRoundTrip() throws {
        let hitDTO = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 100, sizeCm: 62.0)
        let event = SyncEvent(payload: .hit(hitDTO), sourceDeviceID: "watch-1", sentAt: Date(timeIntervalSince1970: 100))
        let data = try JSONEncoder().encode(event)
        let decoded = try JSONDecoder().decode(SyncEvent.self, from: data)
        XCTAssertEqual(decoded, event)
        XCTAssertEqual(decoded.recordID, hitDTO.id)
    }
}

// MARK: - マージ規則

final class RecordMergerTests: XCTestCase {

    private var context: ModelContext!

    override func setUpWithError() throws {
        context = try makeInMemoryContext()
    }

    override func tearDown() {
        context = nil
    }

    func testInsertThenDuplicateIsIgnored() throws {
        let dto = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 100)
        XCTAssertEqual(try RecordMerger.apply(.hit(dto), in: context), .inserted)
        XCTAssertEqual(try RecordMerger.apply(.hit(dto), in: context), .ignoredDuplicate)
        let all = try context.fetch(FetchDescriptor<Hit>())
        XCTAssertEqual(all.count, 1, "重複受信でレコードが増えない（冪等）")
    }

    func testNewerWinsAndStaleIsIgnored() throws {
        let hitID = UUID()
        let tripID = UUID()
        let speciesID = UUID()
        let v1 = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 100, sizeCm: 30)
        XCTAssertEqual(try RecordMerger.apply(.hit(v1), in: context), .inserted)

        // 古い編集は無視される
        let stale = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 50, sizeCm: 99)
        XCTAssertEqual(try RecordMerger.apply(.hit(stale), in: context), .ignoredStale)
        XCTAssertEqual(try fetchHitDTO(id: hitID, in: context)?.sizeCm, 30)

        // 新しい編集が勝つ
        let v2 = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 200, isKept: false, sizeCm: 45)
        XCTAssertEqual(try RecordMerger.apply(.hit(v2), in: context), .updated)
        let stored = try fetchHitDTO(id: hitID, in: context)
        XCTAssertEqual(stored?.sizeCm, 45)
        XCTAssertEqual(stored?.isKept, false)
    }

    func testDeleteBeatsOlderEdit() throws {
        let hitID = UUID()
        let tripID = UUID()
        let speciesID = UUID()
        try RecordMerger.apply(.hit(makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 100)), in: context)

        // 削除（t=300）が編集（t=200）より新しい → 削除が勝つ
        let delete = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 300, isDeleted: true)
        XCTAssertEqual(try RecordMerger.apply(.hit(delete), in: context), .updated)
        XCTAssertEqual(try fetchHitDTO(id: hitID, in: context)?.isDeleted, true)

        let olderEdit = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 200, sizeCm: 50)
        XCTAssertEqual(try RecordMerger.apply(.hit(olderEdit), in: context), .ignoredStale)
        XCTAssertEqual(try fetchHitDTO(id: hitID, in: context)?.isDeleted, true, "古い編集で復活しない")
    }

    func testNewerEditRevivesDeletedRecord() throws {
        let hitID = UUID()
        let tripID = UUID()
        let speciesID = UUID()
        try RecordMerger.apply(.hit(makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 100)), in: context)
        try RecordMerger.apply(.hit(makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 300, isDeleted: true)), in: context)

        // 削除より新しい編集 → 最終更新優先により編集が勝つ（復活する。§3.5 の規則どおり）
        let newerEdit = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 400, sizeCm: 55)
        XCTAssertEqual(try RecordMerger.apply(.hit(newerEdit), in: context), .updated)
        let stored = try fetchHitDTO(id: hitID, in: context)
        XCTAssertEqual(stored?.isDeleted, false)
        XCTAssertEqual(stored?.sizeCm, 55)
    }

    func testBothSidesEditSameHitLastWriterWins() throws {
        let hitID = UUID()
        let tripID = UUID()
        let speciesID = UUID()
        try RecordMerger.apply(.hit(makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 100, sizeCm: 30)), in: context)
        // 端末Aの編集（t=200）と端末Bの編集（t=300）が順不同で届く
        try RecordMerger.apply(.hit(makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 300, sizeCm: 50)), in: context)
        XCTAssertEqual(try RecordMerger.apply(.hit(makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 200, sizeCm: 40)), in: context), .ignoredStale)
        XCTAssertEqual(try fetchHitDTO(id: hitID, in: context)?.sizeCm, 50)
    }

    func testHitAddedToFinishedTripIsAppliedAndTripStaysFinished() throws {
        let tripID = UUID()
        let speciesID = UUID()
        // iPhone 側で終了済みの Trip
        let finished = makeTripDTO(id: tripID, updatedAt: 500, state: .finished, endedAt: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(try RecordMerger.apply(.trip(finished), in: context), .inserted)

        // 終了後に事後追加された Hit（origin.manual）は独立レコードとして適用される
        let manualHit = makeHitDTO(tripID: tripID, speciesID: speciesID, updatedAt: 600, origin: .manual)
        XCTAssertEqual(try RecordMerger.apply(.hit(manualHit), in: context), .inserted)

        // Hit の到着で Trip が active に戻ることはない
        XCTAssertEqual(try fetchTrip(id: tripID, in: context)?.state, .finished)

        // 古い active 版 Trip が遅れて届いても終了は覆らない
        let staleActive = makeTripDTO(id: tripID, updatedAt: 400, state: .active)
        XCTAssertEqual(try RecordMerger.apply(.trip(staleActive), in: context), .ignoredStale)
        XCTAssertEqual(try fetchTrip(id: tripID, in: context)?.state, .finished)
    }

    func testSpeciesRenameMergesByID() throws {
        let speciesID = UUID()
        let date = Date(timeIntervalSince1970: 100)
        let original = SpeciesDTO(id: speciesID, createdAt: date, updatedAt: date, isDeleted: false, schemaVersion: 1, name: "タイ", sortOrder: 0, regionPresetID: nil)
        XCTAssertEqual(try RecordMerger.apply(.species(original), in: context), .inserted)

        var renamed = original
        renamed.name = "マダイ"
        renamed.updatedAt = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(try RecordMerger.apply(.species(renamed), in: context), .updated)

        let descriptor = FetchDescriptor<Species>(predicate: #Predicate { $0.id == speciesID })
        XCTAssertEqual(try context.fetch(descriptor).first?.name, "マダイ")
    }
}

// MARK: - Outbox / ack

final class SyncOutboxTests: XCTestCase {

    private func event(recordID: UUID, updatedAt: TimeInterval) -> SyncEvent {
        let dto = makeHitDTO(id: recordID, tripID: UUID(), speciesID: UUID(), updatedAt: updatedAt)
        return SyncEvent(payload: .hit(dto), sourceDeviceID: "watch-1", sentAt: Date(timeIntervalSince1970: updatedAt))
    }

    func testEnqueueCoalescesPerRecord() {
        let outbox = SyncOutbox()
        let recordID = UUID()
        outbox.enqueue(event(recordID: recordID, updatedAt: 100))
        outbox.enqueue(event(recordID: recordID, updatedAt: 200))
        XCTAssertEqual(outbox.pendingCount, 1, "同レコードは最新スナップショット1件に合体する")
        XCTAssertEqual(outbox.pendingEvents.first?.recordUpdatedAt, Date(timeIntervalSince1970: 200))

        // 古いイベントの再登録では巻き戻らない
        outbox.enqueue(event(recordID: recordID, updatedAt: 150))
        XCTAssertEqual(outbox.pendingEvents.first?.recordUpdatedAt, Date(timeIntervalSince1970: 200))
    }

    func testAcknowledgeRequiresCoveringMark() {
        let outbox = SyncOutbox()
        let recordID = UUID()
        outbox.enqueue(event(recordID: recordID, updatedAt: 200))

        // 印がイベントの版より古い → まだ未完了
        let staleAck = SyncAck(marks: [SyncedRecordMark(recordID: recordID, updatedAt: Date(timeIntervalSince1970: 100))])
        outbox.acknowledge(staleAck)
        XCTAssertEqual(outbox.pendingCount, 1)

        // 印がイベントの版以上 → 完了
        let ack = SyncAck(marks: [SyncedRecordMark(recordID: recordID, updatedAt: Date(timeIntervalSince1970: 200))])
        outbox.acknowledge(ack)
        XCTAssertEqual(outbox.pendingCount, 0)
        XCTAssertFalse(outbox.isPending(recordID: recordID))
    }
}

// MARK: - Coordinator（ループバック統合）

private final class FakeTransport: SyncTransport {
    var onReceiveEvent: ((SyncEvent) -> Void)?
    var onReceiveAck: ((SyncAck) -> Void)?
    weak var peer: FakeTransport?
    func activate() {}
    func send(event: SyncEvent) { peer?.onReceiveEvent?(event) }
    func publishAck(_ ack: SyncAck) { peer?.onReceiveAck?(ack) }
}

final class SyncCoordinatorTests: XCTestCase {

    func testWatchToPhoneSyncAndAck() throws {
        let watchContext = try makeInMemoryContext()
        let phoneContext = try makeInMemoryContext()
        let watchRepository = TripRepository(context: watchContext)
        let phoneRepository = TripRepository(context: phoneContext)

        let watchTransport = FakeTransport()
        let phoneTransport = FakeTransport()
        watchTransport.peer = phoneTransport
        phoneTransport.peer = watchTransport

        let watchCoordinator = SyncCoordinator(repository: watchRepository, transport: watchTransport, deviceID: "watch")
        let phoneCoordinator = SyncCoordinator(repository: phoneRepository, transport: phoneTransport, deviceID: "phone")
        watchCoordinator.start()
        phoneCoordinator.start()

        // Watch 側で釣行開始 + 2ヒット
        let species = try watchRepository.addSpecies(name: "サワラ")
        let trip = try watchRepository.startTrip()
        try watchRepository.addHit(tripID: trip.id, speciesID: species.id, caughtAt: Date(timeIntervalSince1970: 100))
        try watchRepository.addHit(tripID: trip.id, speciesID: species.id, caughtAt: Date(timeIntervalSince1970: 200))

        // iPhone 側に Trip と Hit が届いている
        XCTAssertNotNil(try phoneRepository.trip(id: trip.id))
        let phoneHits = try phoneRepository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(phoneHits), 2)

        // ack が往復し、Watch 側の未同期が解消される
        XCTAssertEqual(watchCoordinator.pendingCount, 0)

        // iPhone 側の魚種改名が Watch に戻る（双方向）
        try phoneRepository.renameSpecies(id: species.id, to: "サワラ（大）")
        XCTAssertEqual(try watchRepository.speciesName(id: species.id), "サワラ（大）")
        XCTAssertEqual(phoneCoordinator.pendingCount, 0)
    }
}

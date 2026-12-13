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
    endedAt: Date? = nil,
    placeID: UUID? = nil,
    placeAssignedAt: TimeInterval? = nil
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
        placeID: placeID,
        keepLimit: nil,
        memo: "",
        tideSnapshot: nil,
        placeAssignedAt: placeAssignedAt.map { Date(timeIntervalSince1970: $0) }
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
        trip.placeID = UUID()
        trip.placeAssignedAt = Date(timeIntervalSince1970: 1_500)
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

    func testFractionalSecondDatesSurviveJSONRoundTrip() throws {
        // レビュー 4-1: マージの重複判定と ack の完了条件は updatedAt の完全一致に
        // 依存する。実運用の Date() は小数秒を持つため、往復後も == が成立することを固定する
        let fractional = Date(timeIntervalSince1970: 100.123456)
        let hitDTO = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 100.123456)
        XCTAssertEqual(hitDTO.updatedAt, fractional)

        let dtoData = try JSONEncoder().encode(hitDTO)
        let decodedDTO = try JSONDecoder().decode(HitDTO.self, from: dtoData)
        XCTAssertEqual(decodedDTO, hitDTO)
        XCTAssertEqual(decodedDTO.updatedAt, fractional, "小数秒を含む Date が JSON 往復で完全一致する")

        let event = SyncEvent(payload: .hit(hitDTO), sourceDeviceID: "watch-1", sentAt: fractional)
        let eventData = try JSONEncoder().encode(event)
        let decodedEvent = try JSONDecoder().decode(SyncEvent.self, from: eventData)
        XCTAssertEqual(decodedEvent, event)
        XCTAssertEqual(decodedEvent.recordUpdatedAt, fractional)

        // ack の印も同様に往復で一致する（完了条件 applied >= event.updatedAt の前提）
        let ack = SyncAck(marks: [SyncedRecordMark(recordID: hitDTO.id, updatedAt: fractional)])
        let ackData = try JSONEncoder().encode(ack)
        let decodedAck = try JSONDecoder().decode(SyncAck.self, from: ackData)
        XCTAssertEqual(decodedAck, ack)
        XCTAssertEqual(decodedAck.appliedUpdatedAt(for: hitDTO.id), fractional)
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
        XCTAssertEqual(try fetchHitDTO(id: hitID, in: context)?.isLogicallyDeleted, true)

        let olderEdit = makeHitDTO(id: hitID, tripID: tripID, speciesID: speciesID, updatedAt: 200, sizeCm: 50)
        XCTAssertEqual(try RecordMerger.apply(.hit(olderEdit), in: context), .ignoredStale)
        XCTAssertEqual(try fetchHitDTO(id: hitID, in: context)?.isLogicallyDeleted, true, "古い編集で復活しない")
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
        XCTAssertEqual(stored?.isLogicallyDeleted, false)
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

    /// 項目30: iPhone で付けた場所が、場所を知らない Watch 側の新しい
    /// スナップショット（終了など）で消えないこと。placeID は
    /// placeAssignedAt によるフィールド単位の最終更新優先で守られる。
    /// それ以外のフィールド（state 等）は従来どおりレコード全体の LWW で進む。
    func testTripPlaceSurvivesNewerSnapshotWithoutPlace() throws {
        let tripID = UUID()
        let placeID = UUID()
        // iPhone 側: 場所を割り当てた釣行（割り当て時刻 t=200）。
        let assigned = makeTripDTO(
            id: tripID, updatedAt: 200, placeID: placeID, placeAssignedAt: 200)
        XCTAssertEqual(try RecordMerger.apply(.trip(assigned), in: context), .inserted)

        // Watch 側: 場所を知らないまま終了したスナップショット（t=300、
        // placeID=nil・割り当て時刻なし）が届く。
        let finishedByWatch = makeTripDTO(
            id: tripID, updatedAt: 300, state: .finished,
            endedAt: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(try RecordMerger.apply(.trip(finishedByWatch), in: context), .updated)

        let stored = try fetchTrip(id: tripID, in: context)
        XCTAssertEqual(stored?.state, .finished, "終了状態は通常の LWW で進む")
        XCTAssertEqual(stored?.placeID, placeID, "場所の割り当てが消えてはいけない")
        XCTAssertEqual(
            stored?.placeAssignedAt, Date(timeIntervalSince1970: 200),
            "割り当て時刻も受信側の値が保たれる")
    }

    /// 項目30: 明示的な解除（未設定に戻す）は placeAssignedAt が進んで
    /// 送られるため、新しいスナップショットとして正しく伝播すること。
    func testTripPlaceUnsetPropagatesWithNewerAssignmentStamp() throws {
        let tripID = UUID()
        let placeID = UUID()
        let assigned = makeTripDTO(
            id: tripID, updatedAt: 200, placeID: placeID, placeAssignedAt: 200)
        XCTAssertEqual(try RecordMerger.apply(.trip(assigned), in: context), .inserted)

        // 解除（placeID=nil・割り当て時刻 t=400）が届く。
        let unset = makeTripDTO(
            id: tripID, updatedAt: 400, placeID: nil, placeAssignedAt: 400)
        XCTAssertEqual(try RecordMerger.apply(.trip(unset), in: context), .updated)
        XCTAssertNil(try fetchTrip(id: tripID, in: context)?.placeID)
        XCTAssertEqual(
            try fetchTrip(id: tripID, in: context)?.placeAssignedAt,
            Date(timeIntervalSince1970: 400))
    }

    /// 項目30: 旧ビルド同士（placeAssignedAt が双方 nil）の移行期でも、
    /// 受信側にある場所が「場所なし」スナップショットで消えないこと。
    func testTripPlaceSurvivesLegacySnapshotWithoutStamps() throws {
        let tripID = UUID()
        let placeID = UUID()
        let legacyAssigned = makeTripDTO(id: tripID, updatedAt: 200, placeID: placeID)
        XCTAssertEqual(try RecordMerger.apply(.trip(legacyAssigned), in: context), .inserted)

        let legacyNewer = makeTripDTO(
            id: tripID, updatedAt: 300, state: .finished,
            endedAt: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(try RecordMerger.apply(.trip(legacyNewer), in: context), .updated)
        XCTAssertEqual(try fetchTrip(id: tripID, in: context)?.placeID, placeID)
    }

    /// 項目30（レビュー中-2）: 解除した後に、古い割り当てスナップショットが
    /// 遅れて届いても場所が復活しないこと。遅着スナップショットは
    /// updatedAt が新しい（レコード判定は .update を通る）ため、
    /// フィールド単位LWWが実際に効く経路を固定する。
    func testTripPlaceUnsetIsNotResurrectedByOlderAssignment() throws {
        let tripID = UUID()
        let placeID = UUID()
        let assigned = makeTripDTO(
            id: tripID, updatedAt: 200, placeID: placeID, placeAssignedAt: 200)
        XCTAssertEqual(try RecordMerger.apply(.trip(assigned), in: context), .inserted)

        let unset = makeTripDTO(
            id: tripID, updatedAt: 400, placeID: nil, placeAssignedAt: 400)
        XCTAssertEqual(try RecordMerger.apply(.trip(unset), in: context), .updated)
        XCTAssertNil(try fetchTrip(id: tripID, in: context)?.placeID)

        // 割り当て時点のスナップショットが、無関係な更新で updatedAt だけ
        // 進んで遅着する（placeAssignedAt は古いまま）。
        let lateAssignment = makeTripDTO(
            id: tripID, updatedAt: 500, placeID: placeID, placeAssignedAt: 200)
        XCTAssertEqual(try RecordMerger.apply(.trip(lateAssignment), in: context), .updated)
        let stored = try fetchTrip(id: tripID, in: context)
        XCTAssertNil(stored?.placeID, "解除した場所が古い割り当てで復活してはいけない")
        XCTAssertEqual(
            stored?.placeAssignedAt, Date(timeIntervalSince1970: 400),
            "割り当て時刻は解除時の値が保たれる")
    }

    /// 項目30（レビュー小-6）: placeAssignedAt を含まない旧形式の JSON
    /// （旧ビルドが送る形式）でも TripDTO が decode でき、値は nil に
    /// なること（後方互換の固定）。
    func testTripDTODecodesLegacyJSONWithoutPlaceAssignedAt() throws {
        let dto = makeTripDTO(
            id: UUID(), updatedAt: 200, placeID: UUID(), placeAssignedAt: 200)
        let data = try JSONEncoder().encode(dto)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object["placeAssignedAt"], "前提: 新形式にはキーが含まれる")
        object.removeValue(forKey: "placeAssignedAt")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(TripDTO.self, from: legacyData)
        XCTAssertNil(decoded.placeAssignedAt)
        XCTAssertEqual(decoded.placeID, dto.placeID)
        XCTAssertEqual(decoded.id, dto.id)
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
    var onActivated: (() -> Void)?
    var onAckPublishFailed: ((SyncAck) -> Void)?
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

// MARK: - 記録するだけの Transport（再起動・剪定・再送テスト用）

private final class RecordingTransport: SyncTransport {
    var onReceiveEvent: ((SyncEvent) -> Void)?
    var onReceiveAck: ((SyncAck) -> Void)?
    var onActivated: (() -> Void)?
    var onAckPublishFailed: ((SyncAck) -> Void)?
    private(set) var sentEvents: [SyncEvent] = []
    private(set) var publishedAcks: [SyncAck] = []
    /// true の間、ack 公開を1回だけ失敗として扱い `onAckPublishFailed` を呼ぶ。
    var failNextAckPublish = false
    func activate() {}
    func send(event: SyncEvent) { sentEvents.append(event) }
    func publishAck(_ ack: SyncAck) {
        if failNextAckPublish {
            failNextAckPublish = false
            onAckPublishFailed?(ack)
            return
        }
        publishedAcks.append(ack)
    }
    func clearSentEvents() { sentEvents.removeAll() }
}

// MARK: - 同期状態の永続化（レビュー 2-1）

final class SyncStateStoreTests: XCTestCase {

    func testPendingEventsPersistAcrossStoreInstances() throws {
        let container = try makeInMemoryContainer()
        let event = SyncEvent(
            payload: .hit(makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 300)),
            sourceDeviceID: "watch-1",
            sentAt: Date(timeIntervalSince1970: 300)
        )

        let store1 = SyncStateStore(context: ModelContext(container))
        try store1.savePendingEvent(event)

        // 新しいコンテキスト（＝再起動後）でも読み戻せる
        let store2 = SyncStateStore(context: ModelContext(container))
        let loaded = try store2.loadPendingEvents()
        XCTAssertEqual(loaded, [event])

        // ack 完了分は取り除かれ、再起動後も戻らない
        try store2.removePendingEvents(recordIDs: [event.recordID])
        let store3 = SyncStateStore(context: ModelContext(container))
        XCTAssertTrue(try store3.loadPendingEvents().isEmpty)
    }

    func testAppliedMarksPersistAndKeepMax() throws {
        let container = try makeInMemoryContainer()
        let recordID = UUID()
        let store1 = SyncStateStore(context: ModelContext(container))
        try store1.saveAppliedMark(recordID: recordID, updatedAt: Date(timeIntervalSince1970: 200))
        // 古い印では進まない
        try store1.saveAppliedMark(recordID: recordID, updatedAt: Date(timeIntervalSince1970: 100))

        let store2 = SyncStateStore(context: ModelContext(container))
        XCTAssertEqual(try store2.loadAppliedMarks()[recordID], Date(timeIntervalSince1970: 200))
    }
}

final class SyncRestartTests: XCTestCase {

    func testOutboxSurvivesCoordinatorRestart() throws {
        let container = try makeInMemoryContainer()

        // 1代目: 相手に届かない transport で釣行開始 + ヒット → 未 ack が残る
        let repository1 = TripRepository(context: ModelContext(container))
        let transport1 = RecordingTransport()
        let coordinator1 = SyncCoordinator(repository: repository1, transport: transport1, deviceID: "watch")
        coordinator1.start()
        let species = try repository1.addSpecies(name: "サワラ")
        let trip = try repository1.startTrip()
        try repository1.addHit(tripID: trip.id, speciesID: species.id)
        let pendingBefore = coordinator1.pendingCount
        XCTAssertGreaterThan(pendingBefore, 0)

        // 2代目: 同じコンテナ・新しいコンテキスト = アプリ再起動相当
        let repository2 = TripRepository(context: ModelContext(container))
        let transport2 = RecordingTransport()
        let coordinator2 = SyncCoordinator(repository: repository2, transport: transport2, deviceID: "watch")
        coordinator2.start()
        XCTAssertEqual(coordinator2.pendingCount, pendingBefore,
                       "再起動しても未 ack イベントが復元され、未同期表示が消えない")
        XCTAssertTrue(coordinator2.outbox.pendingEvents.contains { $0.recordID == trip.id })
        XCTAssertTrue(coordinator2.outbox.pendingEvents.contains { $0.recordID == species.id })
    }

    func testAppliedMarksSurviveCoordinatorRestart() throws {
        let container = try makeInMemoryContainer()

        // 1代目: イベントを1件適用し、ack を公開する
        let repository1 = TripRepository(context: ModelContext(container))
        let transport1 = RecordingTransport()
        let coordinator1 = SyncCoordinator(repository: repository1, transport: transport1, deviceID: "phone")
        coordinator1.start()
        let firstDTO = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 500)
        transport1.onReceiveEvent?(SyncEvent(payload: .hit(firstDTO), sourceDeviceID: "watch"))
        XCTAssertEqual(transport1.publishedAcks.last?.appliedUpdatedAt(for: firstDTO.id),
                       Date(timeIntervalSince1970: 500))

        // 2代目（再起動相当）: 別のイベントを受けたときの ack に、
        // 再起動前の印も含まれていること（送信側の保留が解消し続ける）
        let repository2 = TripRepository(context: ModelContext(container))
        let transport2 = RecordingTransport()
        let coordinator2 = SyncCoordinator(repository: repository2, transport: transport2, deviceID: "phone")
        coordinator2.start()
        let secondDTO = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 600)
        var secondEvent = SyncEvent(payload: .hit(secondDTO), sourceDeviceID: "watch")
        secondEvent.pendingRecordIDs = [firstDTO.id, secondDTO.id]
        transport2.onReceiveEvent?(secondEvent)

        let ack = transport2.publishedAcks.last
        XCTAssertEqual(ack?.appliedUpdatedAt(for: firstDTO.id), Date(timeIntervalSince1970: 500),
                       "再起動前の印が ack に残る")
        XCTAssertEqual(ack?.appliedUpdatedAt(for: secondDTO.id), Date(timeIntervalSince1970: 600))
    }
}

// MARK: - ack の剪定と失敗フォールバック（レビュー 2-2）

final class SyncAckPruningTests: XCTestCase {

    private func makePhoneCoordinator() throws -> (SyncCoordinator, RecordingTransport) {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        let transport = RecordingTransport()
        let coordinator = SyncCoordinator(repository: repository, transport: transport, deviceID: "phone")
        coordinator.start()
        return (coordinator, transport)
    }

    func testAckIsPrunedToPeerPendingSet() throws {
        let (coordinator, transport) = try makePhoneCoordinator()
        // coordinator は weak 参照で transport にぶら下がるため、テスト中は保持する
        // （破棄すると即解放され、受信イベントが処理されなくなる）
        defer { withExtendedLifetime(coordinator) {} }
        let dtoA = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 100)
        let dtoB = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 200)
        // 保留集合の申告なしで2件適用 → ack は両方の印を含む
        transport.onReceiveEvent?(SyncEvent(payload: .hit(dtoA), sourceDeviceID: "watch"))
        transport.onReceiveEvent?(SyncEvent(payload: .hit(dtoB), sourceDeviceID: "watch"))
        XCTAssertEqual(transport.publishedAcks.last?.marks.count, 2)

        // 相手が「保留中は A と C だけ」と申告したら、ack はその積集合だけになる
        // （B の印は落ちる。B は相手側で既に完了しているため不要）
        let dtoC = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 300)
        var eventC = SyncEvent(payload: .hit(dtoC), sourceDeviceID: "watch")
        eventC.pendingRecordIDs = [dtoA.id, dtoC.id]
        transport.onReceiveEvent?(eventC)

        let ack = transport.publishedAcks.last
        XCTAssertEqual(ack?.appliedUpdatedAt(for: dtoA.id), Date(timeIntervalSince1970: 100))
        XCTAssertEqual(ack?.appliedUpdatedAt(for: dtoC.id), Date(timeIntervalSince1970: 300))
        XCTAssertNil(ack?.appliedUpdatedAt(for: dtoB.id), "保留集合にない印は ack から剪定される")
    }

    func testAckPublishFailureFallsBackToReducedAck() throws {
        let (coordinator, transport) = try makePhoneCoordinator()
        // coordinator は weak 参照で transport にぶら下がるため、テスト中は保持する
        // （破棄すると即解放され、受信イベントが処理されなくなる）
        defer { withExtendedLifetime(coordinator) {} }
        // 印を上限（fallbackAckMarks = 100）より多く作る
        let total = SyncCoordinator.fallbackAckMarks + 50
        for i in 0..<total {
            let dto = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: TimeInterval(1_000 + i))
            transport.onReceiveEvent?(SyncEvent(payload: .hit(dto), sourceDeviceID: "watch"))
        }
        XCTAssertEqual(transport.publishedAcks.last?.marks.count, total)

        // 次の ack 公開が失敗したら、縮小 ack（新しい順に上限件数）で再送される
        transport.failNextAckPublish = true
        let extra = makeHitDTO(tripID: UUID(), speciesID: UUID(), updatedAt: 9_999)
        transport.onReceiveEvent?(SyncEvent(payload: .hit(extra), sourceDeviceID: "watch"))

        let fallbackAck = transport.publishedAcks.last
        XCTAssertEqual(fallbackAck?.marks.count, SyncCoordinator.fallbackAckMarks,
                       "失敗時は印を絞った縮小 ack が再送される（握りつぶさない）")
        XCTAssertEqual(fallbackAck?.appliedUpdatedAt(for: extra.id), Date(timeIntervalSince1970: 9_999),
                       "縮小 ack は新しい印を優先して含む")
    }
}

// MARK: - アクティベーション回復時の自動再送（レビュー 2-3）

final class SyncActivationResendTests: XCTestCase {

    func testActivationTriggersResendOfPendingEvents() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        let transport = RecordingTransport()
        let coordinator = SyncCoordinator(repository: repository, transport: transport, deviceID: "watch")
        coordinator.start()

        // ack が返らない相手への送信（未 ack が残る）
        let trip = try repository.startTrip()
        XCTAssertEqual(coordinator.pendingCount, 1)
        XCTAssertEqual(transport.sentEvents.count, 1)

        // セッション未アクティブの間に捨てられた想定で、送信履歴を消してから
        // アクティベーション完了を通知すると、未 ack が自動で再送される
        transport.clearSentEvents()
        transport.onActivated?()
        XCTAssertEqual(transport.sentEvents.count, 1, "アクティベーション回復で未 ack が再送される")
        XCTAssertEqual(transport.sentEvents.first?.recordID, trip.id)
        XCTAssertEqual(transport.sentEvents.first?.pendingRecordIDs, [trip.id],
                       "再送時は保留集合の申告が最新の状態に更新される")
    }
}

import XCTest
import SwiftData
@testable import FishingCore

/// 全データ削除の「削除世代」による復活抑止（重大-2 対応）のテスト。
/// 抑止規則の純粋関数（`DeletionGuard`）、受信マージでの抑止、同期経由の
/// 削除伝播と受信通知（重大-1 の通知経路を含む）を固定する。
final class DeletionEpochTests: XCTestCase {

    private let epoch = Date(timeIntervalSince1970: 2_000)

    // MARK: - 純粋関数（DeletionGuard）

    func testGuardSuppressesTripStartedBeforeEpoch() {
        XCTAssertTrue(DeletionGuard.suppressesTrip(
            startedAt: Date(timeIntervalSince1970: 1_000),
            isLogicallyDeleted: false, epoch: epoch))
        // 開始ちょうど世代時刻も「世代以前」に含める
        XCTAssertTrue(DeletionGuard.suppressesTrip(
            startedAt: epoch, isLogicallyDeleted: false, epoch: epoch))
    }

    func testGuardAllowsTripStartedAfterEpochAndDeletedSnapshots() {
        // 削除後に正規に始めた釣行は抑止しない
        XCTAssertFalse(DeletionGuard.suppressesTrip(
            startedAt: Date(timeIntervalSince1970: 3_000),
            isLogicallyDeleted: false, epoch: epoch))
        // 削除スナップショット自体は世代以前でも常に通す（削除の収束）
        XCTAssertFalse(DeletionGuard.suppressesTrip(
            startedAt: Date(timeIntervalSince1970: 1_000),
            isLogicallyDeleted: true, epoch: epoch))
        // 世代がなければ何も抑止しない
        XCTAssertFalse(DeletionGuard.suppressesTrip(
            startedAt: Date(timeIntervalSince1970: 1_000),
            isLogicallyDeleted: false, epoch: nil))
    }

    func testGuardSuppressesHitCreatedBeforeEpochOnly() {
        XCTAssertTrue(DeletionGuard.suppressesHit(
            createdAt: Date(timeIntervalSince1970: 1_500),
            isLogicallyDeleted: false, epoch: epoch))
        // 作成ちょうど世代時刻も「世代以前」に含める（小-再3: 同時刻は抑止）
        XCTAssertTrue(DeletionGuard.suppressesHit(
            createdAt: epoch, isLogicallyDeleted: false, epoch: epoch))
        XCTAssertFalse(DeletionGuard.suppressesHit(
            createdAt: Date(timeIntervalSince1970: 2_500),
            isLogicallyDeleted: false, epoch: epoch))
        XCTAssertFalse(DeletionGuard.suppressesHit(
            createdAt: Date(timeIntervalSince1970: 1_500),
            isLogicallyDeleted: true, epoch: epoch))
        XCTAssertFalse(DeletionGuard.suppressesHit(
            createdAt: Date(timeIntervalSince1970: 1_500),
            isLogicallyDeleted: false, epoch: nil))
    }

    // MARK: - マージでの抑止

    func testMergerSuppressesPreEpochTripResurrection() throws {
        let context = try makeInMemoryContext()
        _ = try RecordMerger.apply(.deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        // 世代より前に始まった釣行が、世代より新しい updatedAt で届いても
        // （＝削除後の継続操作）復活しない
        let dto = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 3_000),
            isDeleted: false
        )
        let outcome = try RecordMerger.apply(.trip(dto), in: context)
        XCTAssertEqual(outcome, .suppressedByDeletionEpoch)
        let repository = TripRepository(context: context)
        XCTAssertNil(try repository.trip(id: dto.id))
    }

    func testMergerAppliesDeletionAndPostEpochNewTrip() throws {
        let context = try makeInMemoryContext()
        _ = try RecordMerger.apply(.deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        let repository = TripRepository(context: context)

        // 世代以前の釣行の「削除」スナップショットは適用される
        let deleted = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: epoch, isDeleted: true
        )
        let deleteOutcome = try RecordMerger.apply(.trip(deleted), in: context)
        XCTAssertEqual(deleteOutcome, .inserted)
        XCTAssertTrue(try XCTUnwrap(repository.trip(id: deleted.id)).isLogicallyDeleted)

        // 削除後に正規に始めた新しい釣行は消えない
        let newTrip = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 3_000),
            updatedAt: Date(timeIntervalSince1970: 3_000),
            isDeleted: false
        )
        let insertOutcome = try RecordMerger.apply(.trip(newTrip), in: context)
        XCTAssertEqual(insertOutcome, .inserted)
        XCTAssertEqual(try repository.activeTrip()?.id, newTrip.id)
    }

    func testMergerSuppressesHitForDeletedParentTrip() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        // 親釣行を削除済みとして取り込む
        let tripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 1_500),
            isDeleted: true
        )
        _ = try RecordMerger.apply(.trip(tripDTO), in: context)
        // 世代より後に作られたヒットでも、親が削除済みなら受けない
        // （削除後の継続操作で作られたヒットの復活防止）
        let hitDTO = makeHitDTO(
            tripID: tripDTO.id,
            createdAt: Date(timeIntervalSince1970: 5_000),
            updatedAt: Date(timeIntervalSince1970: 5_000)
        )
        let outcome = try RecordMerger.apply(.hit(hitDTO), in: context)
        XCTAssertEqual(outcome, .suppressedByDeletionEpoch)
        XCTAssertNil(try repository.hit(id: hitDTO.id))
    }

    func testRemoteDeletionClearsActiveTripOnReceiver() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        // 受信側に進行中釣行がある状態を作る
        let tripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 1_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(tripDTO), in: context)
        try context.save()
        XCTAssertEqual(try repository.activeTrip()?.id, tripDTO.id)

        // 世代＋削除スナップショットが届くと、進行中釣行は復元されなくなる
        _ = try RecordMerger.apply(.deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        var deletedDTO = tripDTO
        deletedDTO.isLogicallyDeleted = true
        deletedDTO.updatedAt = epoch
        _ = try RecordMerger.apply(.trip(deletedDTO), in: context)
        try context.save()
        XCTAssertNil(try repository.activeTrip())
    }

    /// 中-再1: 削除時刻より後に Watch 側で更新された（updatedAt が削除
    /// 時刻より新しい）世代以前開始の active な Trip に対しても、削除
    /// スナップショットは LWW で stale にならず強制適用される。
    func testMergerForcesDeletionForPreEpochTripDespiteNewerLocalUpdate() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        // Watch 側に進行中釣行がある状態を作る。updatedAt は削除時刻
        // （epoch=2000）より新しい 3000（＝削除後の魚種切替等で進んだ状態）。
        // 世代を記録する前に取り込む（記録後だと非削除スナップショット
        // 自体が世代抑止されるため、ローカル既存レコードとして用意する）。
        let tripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 3_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(tripDTO), in: context)
        try context.save()
        XCTAssertEqual(try repository.activeTrip()?.id, tripDTO.id)

        // 世代が届いた後に、削除スナップショット（updatedAt＝削除時刻）が届く
        _ = try RecordMerger.apply(.deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        var deletedDTO = tripDTO
        deletedDTO.isLogicallyDeleted = true
        deletedDTO.updatedAt = epoch
        let outcome = try RecordMerger.apply(.trip(deletedDTO), in: context)
        try context.save()

        XCTAssertEqual(outcome, .updated)
        XCTAssertTrue(try XCTUnwrap(repository.trip(id: tripDTO.id)).isLogicallyDeleted)
        XCTAssertNil(try repository.activeTrip())
    }

    /// 中-再1 の範囲固定: 世代より後に開始された釣行の削除スナップ
    /// ショットは強制適用の対象外で、従来どおり LWW（より新しい
    /// ローカル編集があれば stale として負ける）。
    func testMergerDeletionForPostEpochTripStillFollowsLWW() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        _ = try RecordMerger.apply(.deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        // 世代（2000）より後に開始され、ローカルで 5000 に更新済みの釣行
        let tripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 3_000),
            updatedAt: Date(timeIntervalSince1970: 5_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(tripDTO), in: context)
        try context.save()

        var deletedDTO = tripDTO
        deletedDTO.isLogicallyDeleted = true
        deletedDTO.updatedAt = Date(timeIntervalSince1970: 4_000)
        let outcome = try RecordMerger.apply(.trip(deletedDTO), in: context)
        try context.save()

        XCTAssertEqual(outcome, .ignoredStale)
        XCTAssertFalse(try XCTUnwrap(repository.trip(id: tripDTO.id)).isLogicallyDeleted)
        XCTAssertEqual(try repository.activeTrip()?.id, tripDTO.id)
    }

    /// 中-再1 の範囲固定: 世代が存在しない場合も強制適用は働かず、
    /// 削除スナップショットは従来どおり LWW で競合する。
    func testMergerDeletionWithoutEpochStillFollowsLWW() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        let tripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 3_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(tripDTO), in: context)
        try context.save()

        var deletedDTO = tripDTO
        deletedDTO.isLogicallyDeleted = true
        deletedDTO.updatedAt = epoch
        let outcome = try RecordMerger.apply(.trip(deletedDTO), in: context)
        try context.save()

        XCTAssertEqual(outcome, .ignoredStale)
        XCTAssertFalse(try XCTUnwrap(repository.trip(id: tripDTO.id)).isLogicallyDeleted)
    }

    /// 中-3: 到着順序が逆（削除スナップショットが世代より先に届く）でも、
    /// 世代の到着時に受信側の突き合わせで Trip が論理削除される。
    /// 先行した削除スナップショットは世代なし＋ローカルが新しいため
    /// LWW で stale として破棄されるが、その後の世代到着で救済される。
    func testMergerReconcilesPreEpochTripWhenEpochArrivesAfterDeletionSnapshot() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        // Watch 側に進行中釣行（updatedAt は削除時刻より新しい 3000）
        let tripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 3_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(tripDTO), in: context)
        try context.save()
        XCTAssertEqual(try repository.activeTrip()?.id, tripDTO.id)

        // 1) 削除スナップショットが世代より先に届く → 世代がないため
        //    強制適用は働かず、LWW で stale として破棄される
        var deletedDTO = tripDTO
        deletedDTO.isLogicallyDeleted = true
        deletedDTO.updatedAt = epoch
        let staleOutcome = try RecordMerger.apply(.trip(deletedDTO), in: context)
        try context.save()
        XCTAssertEqual(staleOutcome, .ignoredStale)
        XCTAssertEqual(try repository.activeTrip()?.id, tripDTO.id, "この時点ではまだ残る")

        // 2) 世代が届く → 突き合わせで世代以前開始の Trip が論理削除される
        let epochOutcome = try RecordMerger.apply(
            .deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        try context.save()
        XCTAssertEqual(epochOutcome, .updated)
        XCTAssertTrue(try XCTUnwrap(repository.trip(id: tripDTO.id)).isLogicallyDeleted)
        XCTAssertNil(try repository.activeTrip())
    }

    /// 中-3 の範囲固定: 世代より後に開始された Trip は、世代到着時の
    /// 突き合わせでも消されない（削除後に正規に始めた釣行の保護）。
    func testMergerEpochReconciliationKeepsPostEpochTrip() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        // 世代（2000）より後に開始された釣行がローカルにある状態で世代が届く
        let postEpochTrip = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 3_000),
            updatedAt: Date(timeIntervalSince1970: 3_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(postEpochTrip), in: context)
        // 世代以前開始の釣行も混ぜ、そちらだけが落ちることを確認する
        let preEpochTrip = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 1_000),
            isDeleted: false
        )
        _ = try RecordMerger.apply(.trip(preEpochTrip), in: context)
        try context.save()

        _ = try RecordMerger.apply(.deletionEpoch(DeletionEpochDTO(deletedAt: epoch)), in: context)
        try context.save()

        XCTAssertTrue(try XCTUnwrap(repository.trip(id: preEpochTrip.id)).isLogicallyDeleted)
        XCTAssertFalse(try XCTUnwrap(repository.trip(id: postEpochTrip.id)).isLogicallyDeleted)
        XCTAssertEqual(try repository.activeTrip()?.id, postEpochTrip.id)
    }

    // MARK: - 世代の永続化

    func testDeletionEpochPersistsAcrossStoreInstances() throws {
        let container = try makeInMemoryContainer()
        let store1 = SyncStateStore(context: ModelContext(container))
        try store1.saveDeletionEpoch(epoch)
        // 古い世代では前進しない
        try store1.saveDeletionEpoch(Date(timeIntervalSince1970: 1_000))

        let store2 = SyncStateStore(context: ModelContext(container))
        XCTAssertEqual(try store2.loadDeletionEpoch(), epoch)
    }

    /// 小-再1: 複数行ある場合も前進可否は全行の max で判定する
    /// （先頭行だけを見ると、最大値より小さい世代で後退しうる）。
    func testSaveDeletionEpochUsesMaxAcrossMultipleRows() throws {
        let context = try makeInMemoryContext()
        let store = SyncStateStore(context: context)
        // わざと複数行（max は 3000 の行）を直接作る
        context.insert(SyncDeletionEpochRecord(deletedAt: epoch))
        context.insert(SyncDeletionEpochRecord(deletedAt: Date(timeIntervalSince1970: 3_000)))
        try context.save()

        // max（3000）より古い世代では前進しない（先頭行の 2000 基準だと誤って前進する）
        try store.saveDeletionEpoch(Date(timeIntervalSince1970: 2_500))
        XCTAssertEqual(try store.loadDeletionEpoch(), Date(timeIntervalSince1970: 3_000))

        // max より新しい世代では前進し、1行に畳まれる
        try store.saveDeletionEpoch(Date(timeIntervalSince1970: 4_000))
        XCTAssertEqual(try store.loadDeletionEpoch(), Date(timeIntervalSince1970: 4_000))
        let rows = try context.fetch(FetchDescriptor<SyncDeletionEpochRecord>())
        XCTAssertEqual(rows.count, 1)
    }

    // MARK: - Outbox の掃除

    func testOutboxPurgeDropsPreEpochNonDeletionEventsOnly() {
        let outbox = SyncOutbox()
        let tripEvent = SyncEvent(
            payload: .trip(makeTripDTO(
                startedAt: Date(timeIntervalSince1970: 100),
                updatedAt: Date(timeIntervalSince1970: 100), isDeleted: false)),
            sourceDeviceID: "watch"
        )
        let hitEvent = SyncEvent(
            payload: .hit(makeHitDTO(
                tripID: tripEvent.recordID,
                createdAt: Date(timeIntervalSince1970: 100),
                updatedAt: Date(timeIntervalSince1970: 100))),
            sourceDeviceID: "watch"
        )
        let deletedTripDTO = makeTripDTO(
            startedAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100), isDeleted: true
        )
        let deletionEvent = SyncEvent(payload: .trip(deletedTripDTO), sourceDeviceID: "watch")
        let species = Species(name: "サワラ")
        let speciesEvent = SyncEvent(payload: .species(SpeciesDTO(species)), sourceDeviceID: "watch")
        for event in [tripEvent, hitEvent, deletionEvent, speciesEvent] {
            outbox.enqueue(event)
        }
        XCTAssertEqual(outbox.pendingCount, 4)

        outbox.purgeSupersededByDeletionEpoch(epoch)

        XCTAssertFalse(outbox.isPending(recordID: tripEvent.recordID))
        XCTAssertFalse(outbox.isPending(recordID: hitEvent.recordID))
        // 削除イベントとマスタは残る
        XCTAssertTrue(outbox.isPending(recordID: deletionEvent.recordID))
        XCTAssertTrue(outbox.isPending(recordID: speciesEvent.recordID))
    }

    // MARK: - 同期経由の通し確認（削除→受信通知→復活防止→新規釣行）

    func testDeleteAllPropagatesAndBlocksResurrection() throws {
        let watchContext = try makeInMemoryContext()
        let phoneContext = try makeInMemoryContext()
        let watchRepository = TripRepository(context: watchContext)
        let phoneRepository = TripRepository(context: phoneContext)

        let watchTransport = LoopbackTransport()
        let phoneTransport = LoopbackTransport()
        watchTransport.peer = phoneTransport
        phoneTransport.peer = watchTransport

        let watchCoordinator = SyncCoordinator(
            repository: watchRepository, transport: watchTransport, deviceID: "watch")
        let phoneCoordinator = SyncCoordinator(
            repository: phoneRepository, transport: phoneTransport, deviceID: "phone")
        var watchNotifications = 0
        watchCoordinator.onDidApplyRemoteChange = { watchNotifications += 1 }
        watchCoordinator.start()
        phoneCoordinator.start()

        // Watch で釣行（1970年開始＝削除世代より前）を同期しておく
        let species = try watchRepository.addSpecies(name: "サワラ")
        let trip = try watchRepository.startTrip(
            startedAt: Date(timeIntervalSince1970: 1_000), currentSpeciesID: species.id)
        try watchRepository.addHit(
            tripID: trip.id, speciesID: species.id,
            caughtAt: Date(timeIntervalSince1970: 1_100))
        XCTAssertNotNil(try phoneRepository.trip(id: trip.id))
        XCTAssertEqual(watchCoordinator.pendingCount, 0)

        // iPhone で全データ削除 → Watch に伝播し、進行中釣行が消え、
        // アプリ層への適用完了通知が発火する（重大-1/-2）
        _ = try phoneRepository.deleteAllUserData()
        XCTAssertNil(try watchRepository.activeTrip())
        XCTAssertGreaterThan(watchNotifications, 0)

        // Watch ローカルでも削除済み釣行への +1 は拒否される
        XCTAssertThrowsError(
            try watchRepository.addHit(tripID: trip.id, speciesID: species.id)
        ) { error in
            guard let repoError = error as? RepositoryError,
                  case .tripDeleted = repoError else {
                return XCTFail("tripDeleted を期待したが \(error)")
            }
        }

        // 削除後に届いた「継続操作」スナップショット（updatedAt は未来）
        // は世代抑止で復活しない
        let resurrection = makeTripDTO(
            id: trip.id,
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date().addingTimeInterval(3_600),
            isDeleted: false
        )
        phoneTransport.onReceiveEvent?(
            SyncEvent(payload: .trip(resurrection), sourceDeviceID: "watch"))
        XCTAssertTrue(
            try XCTUnwrap(phoneRepository.trip(id: trip.id)).isLogicallyDeleted)

        // 削除後に Watch で正規に始めた新しい釣行は同期され、消えない
        let newTrip = try watchRepository.startTrip(currentSpeciesID: species.id)
        let synced = try phoneRepository.trip(id: newTrip.id)
        XCTAssertNotNil(synced)
        XCTAssertFalse(try XCTUnwrap(synced).isLogicallyDeleted)
    }

    // MARK: - ファクトリ

    private func makeTripDTO(
        id: UUID = UUID(),
        startedAt: Date,
        updatedAt: Date,
        isDeleted: Bool
    ) -> TripDTO {
        TripDTO(
            id: id,
            createdAt: startedAt,
            updatedAt: updatedAt,
            isDeleted: isDeleted,
            schemaVersion: 1,
            startedAt: startedAt,
            endedAt: nil,
            timeZoneID: "Asia/Tokyo",
            state: .active,
            kind: .boat,
            latitude: nil,
            longitude: nil,
            placeID: nil,
            keepLimit: nil,
            memo: "",
            tideSnapshot: nil
        )
    }

    private func makeHitDTO(
        tripID: UUID,
        createdAt: Date,
        updatedAt: Date
    ) -> HitDTO {
        HitDTO(
            id: UUID(),
            createdAt: createdAt,
            updatedAt: updatedAt,
            isDeleted: false,
            schemaVersion: 1,
            tripID: tripID,
            speciesID: UUID(),
            caughtAt: createdAt,
            timeZoneID: "Asia/Tokyo",
            isKept: true,
            sizeCm: nil,
            origin: .watch
        )
    }
}

/// テスト用の双方向ループバック Transport（SyncTests の FakeTransport と同型）。
private final class LoopbackTransport: SyncTransport {
    var onReceiveEvent: ((SyncEvent) -> Void)?
    var onReceiveAck: ((SyncAck) -> Void)?
    var onActivated: (() -> Void)?
    var onAckPublishFailed: ((SyncAck) -> Void)?
    weak var peer: LoopbackTransport?
    func activate() {}
    func send(event: SyncEvent) { peer?.onReceiveEvent?(event) }
    func publishAck(_ ack: SyncAck) { peer?.onReceiveAck?(ack) }
}

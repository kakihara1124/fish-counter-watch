import Foundation

/// リポジトリ・伝送・マージ・ack を束ねる同期コーディネータ（技術設計書 §3.2）。
///
/// 送信側の流れ:
/// `TripRepository` の変更 → `onRecordChange` → イベント化して `SyncOutbox` へ登録
/// → `SyncTransport` で送信。ack が返ったら outbox から取り除く（＝同期完了）。
///
/// 受信側の流れ:
/// イベント受信 → `RecordMerger` で自ストアへ適用 → save → 適用済みの印を更新
/// → 累積 ack を相手へ返す。
///
/// 方向について: 本クラスは Watch / iPhone のどちらでも同じように使う。
/// 釣行データは主に Watch → iPhone、魚種マスタ等の変更は主に iPhone → Watch だが、
/// 仕組みとしては双方向対称（レコード単位 upsert ＋ 最終更新優先）であり、
/// 方向ごとの分岐は持たない（§3.3 の配信も同じ経路に乗る）。
///
/// スレッドについて: リポジトリの `ModelContext` と同一の実行コンテキストで
/// 動作させること。WCSession のコールバックが別キューで来る場合は、
/// アプリ側で本クラスのメソッド呼び出しをそのコンテキストへ寄せる。
public final class SyncCoordinator {

    private let repository: TripRepository
    private let transport: SyncTransport
    private let deviceID: String

    /// 未 ack イベントの保持（未同期の可視化・再送に使う）。
    public let outbox = SyncOutbox()

    /// 受信側として適用済みの印（recordID → 適用済みの最新 updatedAt）。
    private var appliedMarks: [UUID: Date] = [:]

    public init(repository: TripRepository, transport: SyncTransport, deviceID: String) {
        self.repository = repository
        self.transport = transport
        self.deviceID = deviceID
    }

    /// 配線して同期を開始する。
    public func start() {
        repository.onRecordChange = { [weak self] payload in
            self?.send(payload)
        }
        transport.onReceiveEvent = { [weak self] event in
            self?.receive(event)
        }
        transport.onReceiveAck = { [weak self] ack in
            self?.outbox.acknowledge(ack)
        }
        transport.activate()
    }

    // MARK: - 状態

    /// 未同期（未 ack）のレコード数。ホーム画面等の同期状態表示に使う（§8.2 リスク4）。
    public var pendingCount: Int {
        outbox.pendingCount
    }

    public var hasPendingRecords: Bool {
        !outbox.isEmpty
    }

    /// 接続回復時などに、未 ack イベントをまとめて再送する。
    /// transferUserInfo 側にもキューが残っているため二重送信になりうるが、
    /// 受信側のマージは冪等（id + updatedAt）なので安全。
    public func resendPending() {
        for event in outbox.pendingEvents {
            transport.send(event: event)
        }
    }

    // MARK: - 送信

    private func send(_ payload: SyncPayload) {
        let event = SyncEvent(payload: payload, sourceDeviceID: deviceID)
        outbox.enqueue(event)
        transport.send(event: event)
    }

    // MARK: - 受信

    private func receive(_ event: SyncEvent) {
        do {
            _ = try RecordMerger.apply(event.payload, in: repository.context)
            try repository.context.save()
        } catch {
            // 適用に失敗したイベントについては印を進めない。
            // 送信側では未 ack のまま残り、再送で回復する余地を残す。
            return
        }
        // 印は「少なくともその版まで適用済み」を表す。
        // 既存の方が新しい（stale 受信）場合でも、その版は保持していることに
        // 変わりはないため、印は max で進める。
        let current = appliedMarks[event.recordID] ?? .distantPast
        appliedMarks[event.recordID] = max(current, event.recordUpdatedAt)
        transport.publishAck(currentAck())
    }

    private func currentAck() -> SyncAck {
        let marks = appliedMarks.map { SyncedRecordMark(recordID: $0.key, updatedAt: $0.value) }
        return SyncAck(marks: marks)
    }
}

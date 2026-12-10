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
/// 再起動耐性（レビュー 2-1 対応）:
/// 未 ack イベントと適用済みの印は `SyncStateStore`（リポジトリと同じ
/// コンテキスト）に永続化し、`start()` で復元する。これにより
/// 「ack を受け取るまで送信側に残る」不変条件（§1.3）が再起動を跨いで保たれ、
/// 再起動前の印が ack から消えて保留イベントが解消しなくなることもない。
///
/// ack の剪定（レビュー 2-2 対応）:
/// ack は原則として「相手が保留中と申告したレコード集合」との積集合だけを返す
/// （相手は各イベントに保留集合を載せる）。申告がない場合は上限
/// （`maxAckMarks`）付きで新しい順に返す。公開に失敗した通知を受けたら、
/// さらに絞った縮小 ack（`fallbackAckMarks`）で再送を試みる。
///
/// 方向について: 本クラスは Watch / iPhone のどちらでも同じように使う。
/// 釣行データは主に Watch → iPhone、魚種マスタ等の変更は主に iPhone → Watch だが、
/// 仕組みとしては双方向対称（レコード単位 upsert ＋ 最終更新優先）であり、
/// 方向ごとの分岐は持たない（§3.3 の配信も同じ経路に乗る）。
///
/// スレッドについて: リポジトリの `ModelContext` と同一の実行コンテキストで
/// 動作させること。WCSession のコールバックが別キューで来る場合は、
/// アプリ側で本クラスのメソッド呼び出しをそのコンテキストへ寄せる。
///
/// **保持について（レビュー N-1）**: 本クラスはリポジトリの `onRecordChange` と
/// transport の各コールバックから `[weak self]` で参照される。したがって
/// **アプリは本クラスのインスタンスをアプリの生存期間中ずっと強参照で
/// 保持しなければならない**。保持を外すと、クラッシュもログもなく同期だけが
/// 静かに停止する。アプリ側の所有者は1箇所に決めること
/// （FishCounterWatch アプリでは App ルートの `AppModel` が保持する）。
public final class SyncCoordinator {

    /// ack に載せる印の上限（相手の保留集合が不明な場合の安全弁。レビュー 2-2）。
    public static let maxAckMarks = 1000
    /// ack 公開の失敗時に再送する縮小 ack の印の上限（レビュー 2-2）。
    public static let fallbackAckMarks = 100

    private let repository: TripRepository
    private let transport: SyncTransport
    private let deviceID: String
    private let stateStore: SyncStateStore

    /// 未 ack イベントの保持（未同期の可視化・再送に使う）。永続化つき。
    public let outbox: SyncOutbox

    /// リモート変更の適用が完了したときにアプリ層へ知らせる通知
    /// （フェーズB-3レビュー 重大-1 対応）。
    ///
    /// 受信イベントをストアへ適用し save が成功した後に発火する
    /// （実際に変化があった .inserted / .updated の場合のみ。stale・重複・
    /// 世代抑止では発火しない）。アプリ層はこれを受けて表示状態の再読込と
    /// 派生データ（Watch のコンプリケーションスナップショット等）の
    /// 再構築を行う。未設定なら何も起きない（従来動作）。
    public var onDidApplyRemoteChange: (() -> Void)?

    /// 受信側として適用済みの印（recordID → 適用済みの最新 updatedAt）。
    /// `start()` でストアから復元し、受信のたびにストアへも書く。
    private var appliedMarks: [UUID: Date] = [:]

    /// 相手が直近のイベントで申告した保留中レコード集合（ack 剪定用）。
    /// nil は「まだ申告を受けていない」状態。
    private var peerPendingRecordIDs: Set<UUID>?

    private var isStarted = false
    /// 縮小 ack の再送が失敗通知を再帰させるのを防ぐフラグ。
    private var isRepublishingFallbackAck = false

    public init(repository: TripRepository, transport: SyncTransport, deviceID: String) {
        self.repository = repository
        self.transport = transport
        self.deviceID = deviceID
        self.stateStore = SyncStateStore(context: repository.context)
        self.outbox = SyncOutbox(store: stateStore)
    }

    /// 配線して同期を開始する。2回呼んでも配線は二重にならない。
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        // 再起動前の状態を復元する（レビュー 2-1）。
        outbox.restoreFromStore()
        if let marks = try? stateStore.loadAppliedMarks() {
            appliedMarks = marks
        }

        repository.onRecordChange = { [weak self] payload in
            self?.send(payload)
        }
        transport.onReceiveEvent = { [weak self] event in
            self?.receive(event)
        }
        transport.onReceiveAck = { [weak self] ack in
            self?.outbox.acknowledge(ack)
        }
        transport.onActivated = { [weak self] in
            // セッションが送信可能になったら、未アクティブの間に捨てられた
            // 送信を含む未 ack をまとめて流す（レビュー 2-3）。
            self?.resendPending()
        }
        transport.onAckPublishFailed = { [weak self] _ in
            self?.republishFallbackAck()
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
    /// 再送時は保留集合の申告を最新の状態に更新してから送る。
    public func resendPending() {
        let pendingIDs = outbox.pendingRecordIDs
        for var event in outbox.pendingEvents {
            event.pendingRecordIDs = pendingIDs
            transport.send(event: event)
        }
    }

    // MARK: - 送信

    private func send(_ payload: SyncPayload) {
        // 全データ削除を実行した端末自身も世代を台帳へ記録する（重大-2）。
        // 自分が削除した世代より前のデータは、相手から戻ってきても
        // 受信側の世代抑止で弾けるようにするため。
        if case .deletionEpoch(let dto) = payload {
            try? stateStore.saveDeletionEpoch(dto.deletedAt)
            outbox.purgeSupersededByDeletionEpoch(dto.deletedAt)
        }
        var event = SyncEvent(payload: payload, sourceDeviceID: deviceID)
        outbox.enqueue(event)
        // 保留集合は enqueue 後の状態で申告する（自レコードを含む）。
        event.pendingRecordIDs = outbox.pendingRecordIDs
        transport.send(event: event)
    }

    // MARK: - 受信

    private func receive(_ event: SyncEvent) {
        // 相手の保留集合の申告は、適用の成否によらず ack 剪定の材料として取り込む。
        if let pending = event.pendingRecordIDs {
            peerPendingRecordIDs = Set(pending)
        }
        let outcome: MergeOutcome
        do {
            outcome = try RecordMerger.apply(event.payload, in: repository.context)
            try repository.context.save()
        } catch {
            // 適用に失敗したイベントについては印を進めない。
            // 送信側では未 ack のまま残り、再送で回復する余地を残す。
            return
        }
        // 削除世代を受けたら、自側の保留イベントのうち世代で抑止される
        // ものを掃除する（重大-2: 削除済み釣行の継続操作で作った未送信
        // ヒット等を、再接続のたびに送り直さないため）。
        if case .deletionEpoch(let dto) = event.payload {
            outbox.purgeSupersededByDeletionEpoch(dto.deletedAt)
        }
        // 実際に変化があった場合のみ、アプリ層へ適用完了を通知する
        // （重大-1: Watch セッション再読込・スナップショット再書の契機）。
        if outcome == .inserted || outcome == .updated {
            onDidApplyRemoteChange?()
        }
        // 印は「少なくともその版まで適用済み」を表す。
        // 既存の方が新しい（stale 受信）場合でも、その版は保持していることに
        // 変わりはないため、印は max で進める。ストアにも永続化する（2-1）。
        let current = appliedMarks[event.recordID] ?? .distantPast
        let newMark = max(current, event.recordUpdatedAt)
        appliedMarks[event.recordID] = newMark
        try? stateStore.saveAppliedMark(recordID: event.recordID, updatedAt: newMark)
        transport.publishAck(currentAck())
    }

    // MARK: - ack の構築（剪定つき）

    /// 現在の ack を構築する。
    ///
    /// 剪定戦略（レビュー 2-2）:
    /// - 相手の保留集合が分かっている場合は、その集合に含まれる印だけを返す。
    ///   保留が解消すれば ack は自然に小さくなり、サイズ上限に達して
    ///   全 ack が止まる事態を構造的に避ける
    /// - 分からない場合は全印を新しい順に `limit` 件まで返す（安全弁）
    private func currentAck(limit: Int = SyncCoordinator.maxAckMarks) -> SyncAck {
        var marks = appliedMarks.map { SyncedRecordMark(recordID: $0.key, updatedAt: $0.value) }
        if let pending = peerPendingRecordIDs {
            marks = marks.filter { pending.contains($0.recordID) }
        }
        if marks.count > limit {
            marks = marks
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(limit)
                .map { $0 }
        }
        return SyncAck(marks: marks)
    }

    /// ack 公開の失敗時に、印をさらに絞った縮小 ack で再送を試みる（レビュー 2-2）。
    /// 縮小 ack 自体の失敗では再帰しない（次の受信時に通常 ack で再び試みる）。
    private func republishFallbackAck() {
        guard !isRepublishingFallbackAck else { return }
        isRepublishingFallbackAck = true
        transport.publishAck(currentAck(limit: SyncCoordinator.fallbackAckMarks))
        isRepublishingFallbackAck = false
    }
}

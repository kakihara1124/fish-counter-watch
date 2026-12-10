import Foundation

/// 未 ack イベントの保持（送信側）。
///
/// 役割（技術設計書 §3.2 / リスク §8.2-4）:
/// - Watch は iPhone から ack（適用済みの印）が返るまで、そのレコードを
///   「未同期」として保持し、未同期であることを可視化できるようにする
/// - `transferUserInfo` 自体が OS 側でキューイングと再送を担うため、
///   本クラスの保持は「配送そのもの」ではなく「ack による完了確認」のためのもの
///
/// 合体（coalesce）: イベントはレコード全体のスナップショットなので、
/// 同一レコードについては最新の1件だけを保持すれば十分。
/// 古い未 ack イベントは新しいイベントで置き換える。
public final class SyncOutbox {

    /// 未 ack のイベント（レコードID → イベント）。
    private var eventsByRecordID: [UUID: SyncEvent] = [:]

    /// 永続化ストア（レビュー 2-1 対応）。nil の場合はインメモリのみで動作する
    /// （単体テスト等）。通常は `SyncCoordinator` がリポジトリと同じ
    /// コンテキストのストアを渡す。
    private let store: SyncStateStore?

    public init(store: SyncStateStore? = nil) {
        self.store = store
    }

    /// 起動時にストアから未 ack イベントを再構築する（レビュー 2-1 対応）。
    ///
    /// これにより、アプリ再起動後も「ack を受け取るまで送信側に残る」という
    /// 不変条件（§1.3）が保たれ、未同期の可視化と再送の対象が消えない。
    /// 既にメモリ上にあるイベントの方が新しい場合はそちらを残す。
    public func restoreFromStore() {
        guard let store, let events = try? store.loadPendingEvents() else { return }
        for event in events {
            if let existing = eventsByRecordID[event.recordID],
               existing.recordUpdatedAt >= event.recordUpdatedAt {
                continue
            }
            eventsByRecordID[event.recordID] = event
        }
    }

    /// イベントを登録する。同レコードの古い未 ack イベントは置き換える
    /// （ただし、既存の方が新しい場合は既存を残す）。
    /// ストアがある場合は永続化も行う。
    public func enqueue(_ event: SyncEvent) {
        if let existing = eventsByRecordID[event.recordID],
           existing.recordUpdatedAt >= event.recordUpdatedAt {
            return
        }
        eventsByRecordID[event.recordID] = event
        try? store?.savePendingEvent(event)
    }

    /// ack を適用し、カバーされたイベントを完了として取り除く。
    ///
    /// 完了条件: ack の印が「そのレコードについて、イベントの updatedAt 以上を
    /// 適用済み」と示していること。印が古い場合は、受信側はまだその版を
    /// 適用していないので未完了のまま残す。
    public func acknowledge(_ ack: SyncAck) {
        let completed = eventsByRecordID.filter { _, event in
            guard let applied = ack.appliedUpdatedAt(for: event.recordID) else { return false }
            return applied >= event.recordUpdatedAt
        }
        guard !completed.isEmpty else { return }
        for recordID in completed.keys {
            eventsByRecordID.removeValue(forKey: recordID)
        }
        try? store?.removePendingEvents(recordIDs: Set(completed.keys))
    }

    /// 全データ削除の世代を契機に、送っても相手側で世代抑止される
    /// 保留イベントを掃除する（重大-2 対応。判定は `DeletionGuard`）。
    /// 削除イベント・マスタ・世代イベントは残す（削除の収束に必要）。
    public func purgeSupersededByDeletionEpoch(_ epoch: Date) {
        let doomed = eventsByRecordID.filter { _, event in
            DeletionGuard.suppressesPendingEvent(payload: event.payload, epoch: epoch)
        }
        guard !doomed.isEmpty else { return }
        for recordID in doomed.keys {
            eventsByRecordID.removeValue(forKey: recordID)
        }
        try? store?.removePendingEvents(recordIDs: Set(doomed.keys))
    }

    /// 未 ack のイベント一覧（再送・状態表示用）。
    public var pendingEvents: [SyncEvent] {
        Array(eventsByRecordID.values)
    }

    /// 未 ack のレコードID集合（イベントへの保留集合の申告に使う。レビュー 2-2）。
    public var pendingRecordIDs: [UUID] {
        Array(eventsByRecordID.keys)
    }

    public var pendingCount: Int {
        eventsByRecordID.count
    }

    public var isEmpty: Bool {
        eventsByRecordID.isEmpty
    }

    /// 指定レコードが未同期かどうか。
    public func isPending(recordID: UUID) -> Bool {
        eventsByRecordID[recordID] != nil
    }
}

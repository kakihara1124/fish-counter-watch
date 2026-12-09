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

    public init() {}

    /// イベントを登録する。同レコードの古い未 ack イベントは置き換える
    /// （ただし、既存の方が新しい場合は既存を残す）。
    public func enqueue(_ event: SyncEvent) {
        if let existing = eventsByRecordID[event.recordID],
           existing.recordUpdatedAt >= event.recordUpdatedAt {
            return
        }
        eventsByRecordID[event.recordID] = event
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
        for recordID in completed.keys {
            eventsByRecordID.removeValue(forKey: recordID)
        }
    }

    /// 未 ack のイベント一覧（再送・状態表示用）。
    public var pendingEvents: [SyncEvent] {
        Array(eventsByRecordID.values)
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

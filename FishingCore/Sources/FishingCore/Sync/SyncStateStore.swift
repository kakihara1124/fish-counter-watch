import Foundation
import SwiftData

/// 同期の「送信待ちイベント」を永続化する内部レコード（レビュー 2-1 対応）。
///
/// これは業務データではなく同期の台帳であり、WatchConnectivity の同期対象
/// （Trip / Hit / Species / Place）には含まれない。端末ローカルにのみ存在する。
/// CloudKit を有効化する際は、この2モデルを CloudKit 対象外の構成に分けること
/// （釣行データの構成とは別に、ローカル専用構成で保持する想定）。
@Model
public final class SyncPendingEvent {
    public var recordID: UUID = UUID()
    /// `SyncEvent` を JSON エンコードしたもの（イベント全体を復元できる形で保持する）。
    public var eventData: Data = Data()
    /// 対象レコードの更新時刻（ack の完了判定・合体の新旧比較に使う）。
    public var recordUpdatedAt: Date = Date()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(recordID: UUID, eventData: Data, recordUpdatedAt: Date) {
        self.recordID = recordID
        self.eventData = eventData
        self.recordUpdatedAt = recordUpdatedAt
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

/// 同期の「適用済みの印」を永続化する内部レコード（レビュー 2-1 対応）。
///
/// 受信側が「そのレコードを、この更新時刻まで適用済み」と申告するための台帳。
/// アプリ再起動後も ack に再起動前の印を含められるよう、インメモリではなく
/// ストアに保持する（インメモリだけだと再起動前の印が消え、送信側の保留
/// イベントが永遠に完了扱いにならない。レビュー 2-1 の問題2）。
@Model
public final class SyncAppliedMark {
    public var recordID: UUID = UUID()
    public var appliedUpdatedAt: Date = Date()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(recordID: UUID, appliedUpdatedAt: Date) {
        self.recordID = recordID
        self.appliedUpdatedAt = appliedUpdatedAt
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

/// 全データ削除の「削除世代」を永続化する内部レコード（重大-2 対応）。
///
/// 世代は端末ローカルの同期台帳であり、業務データではない。値は最大1行だけ
/// 保持し、新しい削除が来たら前進させる（`SyncStateStore` 参照）。
/// 設計判断の詳細は `DeletionEpoch.swift` の doc を参照。
@Model
public final class SyncDeletionEpochRecord {
    /// 世代の識別子＝削除を実行した時刻。
    public var deletedAt: Date = Date()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(deletedAt: Date) {
        self.deletedAt = deletedAt
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

/// 同期状態（未 ack イベントと適用済みの印）の永続化ストア（レビュー 2-1 対応）。
///
/// リポジトリと同じ `ModelContext` を共有する前提（スレッド契約もリポジトリと同一）。
/// 起動時の再構築:
/// - 送信側: `loadPendingEvents()` で前回終了時点の未 ack イベントを復元し、
///   `SyncOutbox` へ戻すことで「ack を受け取るまで送信側に残る」不変条件（§1.3）を
///   再起動を跨いで満たす
/// - 受信側: `loadAppliedMarks()` で適用済みの印を復元し、再起動後も ack が
///   過去の印を含めて返せるようにする
public final class SyncStateStore {

    private let context: ModelContext

    public init(context: ModelContext) {
        self.context = context
    }

    // MARK: - 未 ack イベント（送信側）

    /// 永続化された未 ack イベントをすべて読み出す（起動時の再構築用）。
    /// 壊れたデータが混じっていた場合は、その行を捨てて読める分だけ返す。
    public func loadPendingEvents() throws -> [SyncEvent] {
        let rows = try context.fetch(FetchDescriptor<SyncPendingEvent>())
        let decoder = JSONDecoder()
        return rows.compactMap { try? decoder.decode(SyncEvent.self, from: $0.eventData) }
    }

    /// イベントを永続化する（同レコードは最新スナップショット1件に合体）。
    /// 既存の方が新しい場合は既存を残す（`SyncOutbox.enqueue` と同じ規則）。
    public func savePendingEvent(_ event: SyncEvent) throws {
        let recordID = event.recordID
        let descriptor = FetchDescriptor<SyncPendingEvent>(
            predicate: #Predicate { $0.recordID == recordID }
        )
        if let existing = try context.fetch(descriptor).first {
            guard existing.recordUpdatedAt < event.recordUpdatedAt else { return }
            existing.eventData = try JSONEncoder().encode(event)
            existing.recordUpdatedAt = event.recordUpdatedAt
            existing.updatedAt = Date()
        } else {
            let row = SyncPendingEvent(
                recordID: recordID,
                eventData: try JSONEncoder().encode(event),
                recordUpdatedAt: event.recordUpdatedAt
            )
            context.insert(row)
        }
        try context.save()
    }

    /// ack で完了したレコードの行を取り除く。
    public func removePendingEvents(recordIDs: Set<UUID>) throws {
        guard !recordIDs.isEmpty else { return }
        let rows = try context.fetch(FetchDescriptor<SyncPendingEvent>())
        var changed = false
        for row in rows where recordIDs.contains(row.recordID) {
            context.delete(row)
            changed = true
        }
        if changed {
            try context.save()
        }
    }

    // MARK: - 適用済みの印（受信側）

    /// 永続化された印をすべて読み出す（起動時の再構築用）。
    public func loadAppliedMarks() throws -> [UUID: Date] {
        let rows = try context.fetch(FetchDescriptor<SyncAppliedMark>())
        var marks: [UUID: Date] = [:]
        for row in rows {
            marks[row.recordID] = max(marks[row.recordID] ?? .distantPast, row.appliedUpdatedAt)
        }
        return marks
    }

    // MARK: - 削除世代（重大-2 対応）

    /// 現在の削除世代（なければ nil）。受信適用のたびに読むため、
    /// 呼び出しは `RecordMerger` / `SyncCoordinator` から行う。
    public func loadDeletionEpoch() throws -> Date? {
        try context.fetch(FetchDescriptor<SyncDeletionEpochRecord>())
            .map(\.deletedAt)
            .max()
    }

    /// 世代を記録する。既存より古い世代では進めない（世代は単調に前進する）。
    /// 前進可否は `loadDeletionEpoch()` と同じく全行の max で判定する
    /// （小-再1: 複数行ある場合に順序不定の先頭行だけで判定すると、
    /// 世代が後退しうるため）。
    public func saveDeletionEpoch(_ deletedAt: Date) throws {
        let rows = try context.fetch(FetchDescriptor<SyncDeletionEpochRecord>())
        if let currentMax = rows.map(\.deletedAt).max() {
            guard currentMax < deletedAt else { return }
            // 最大値を持つ行を残して前進させ、残りは畳む（1行に保つ）。
            let keeper = rows.first { $0.deletedAt == currentMax } ?? rows[0]
            keeper.deletedAt = deletedAt
            keeper.updatedAt = Date()
            for extra in rows where extra !== keeper {
                context.delete(extra)
            }
        } else {
            context.insert(SyncDeletionEpochRecord(deletedAt: deletedAt))
        }
        try context.save()
    }

    /// 印を永続化する。既存の印より古い場合は進めない（印は max で単調に進む）。
    public func saveAppliedMark(recordID: UUID, updatedAt: Date) throws {
        let descriptor = FetchDescriptor<SyncAppliedMark>(
            predicate: #Predicate { $0.recordID == recordID }
        )
        if let existing = try context.fetch(descriptor).first {
            guard existing.appliedUpdatedAt < updatedAt else { return }
            existing.appliedUpdatedAt = updatedAt
            existing.updatedAt = Date()
        } else {
            context.insert(SyncAppliedMark(recordID: recordID, appliedUpdatedAt: updatedAt))
        }
        try context.save()
    }
}

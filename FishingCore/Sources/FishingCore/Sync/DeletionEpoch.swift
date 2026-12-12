import Foundation

/// 全データ削除の「削除世代」（フェーズB-3レビュー 重大-2 対応。2026-12-10）。
///
/// ## 問題
/// 通常の編集競合は最終更新優先（LWW）でよいが、全データ削除はユーザーの
/// 明示的な消去操作であり、同じ規則では守れない。削除時点で相手デバイスが
/// 圏外のまま釣行を継続すると、削除後に作られた Hit や更新された Trip の
/// `updatedAt` は削除時刻より新しくなり、再接続時に「新しい編集」として
/// 削除済みデータが復活してしまう。
///
/// ## 設計（既存アーキテクチャに収まる最小構成）
/// - 世代の識別子は「削除を実行した時刻」(`deletedAt`) とする。世代番号の
///   発番・永続化のための専用カウンタは持たず、単調な時刻で代用する
///   （全削除は低頻度の操作であり、同時刻に2回走る実害はない）。
/// - 世代は通常の同期イベント（`SyncPayload.deletionEpoch`）として配信する。
///   追加の配信チャネルは作らない。受信側は `SyncStateStore` に世代を
///   永続化し（最大値のみ保持）、送信側（削除した端末自身）も送信時に
///   自分のストアへ記録する。これにより両端末が同じ世代を持つ。
/// - 抑止規則は純粋関数 `DeletionGuard` に切り出し、`RecordMerger` の
///   受信適用と `SyncOutbox` の保留イベント掃除の両方から使う。
///
/// ## 抑止規則（`DeletionGuard`）
/// - Trip: 世代より前に**開始された**釣行の、削除でないスナップショットは
///   適用しない。削除後に正規に始めた釣行（開始時刻が世代より後）は対象外。
/// - Hit: 世代以前に**作成された**ヒット、および、親 Trip が受信側で
///   論理削除済みのヒット（削除後の継続操作で作られたものを含む）は
///   適用しない。後者は `RecordMerger` が親を引いて判定する。
/// - 論理削除スナップショット自体は常に対象外（削除の収束を妨げない）。
///   加えて、世代以前に開始された釣行の削除スナップショットは
///   `RecordMerger` が LWW を経ずに強制適用する（再レビュー 中-再1）。
///   世代より後に開始された釣行の削除は従来どおり LWW で競合する。
/// - Species / Place / Field は対象外: マスタの編集は iPhone 側のみで、削除後の
///   復活は reseed（プリセット再投入）という明示操作だけが正規経路であり、
///   世代で弾くと reseed の配信まで止めてしまうため。
public struct DeletionEpochDTO: Codable, Sendable, Equatable {
    /// 削除を実行した時刻。これが世代の識別子になる。
    public var deletedAt: Date

    public init(deletedAt: Date) {
        self.deletedAt = deletedAt
    }

    /// 世代イベントのレコード ID（固定）。Outbox の合体・ack の印は
    /// レコード ID 単位で動くため、世代も1レコードとして扱う。
    public static let recordID = UUID(uuidString: "00000000-0000-0000-0000-0000000000DE")!
}

/// 削除世代による復活抑止の判定（純粋関数）。
public enum DeletionGuard {

    /// その Trip スナップショットを世代で抑止するか。
    /// 削除スナップショットは常に適用する（削除の伝播そのもの）。
    public static func suppressesTrip(
        startedAt: Date, isLogicallyDeleted: Bool, epoch: Date?
    ) -> Bool {
        guard let epoch, !isLogicallyDeleted else { return false }
        return startedAt <= epoch
    }

    /// その Hit スナップショットを世代だけで抑止するか（親 Trip の削除
    /// 状態による抑止は、ストアを引く必要があるため `RecordMerger` 側）。
    public static func suppressesHit(
        createdAt: Date, isLogicallyDeleted: Bool, epoch: Date?
    ) -> Bool {
        guard let epoch, !isLogicallyDeleted else { return false }
        return createdAt <= epoch
    }

    /// 未 ack 保留イベントを、世代の受信（または削除の実行）を契機に
    /// 掃除してよいか。削除でない Trip/Hit のうち世代以前に更新された
    /// ものは、相手に送っても世代で抑止されるため保持する意味がない。
    /// 削除イベントとマスタ（Species/Place/Field）・世代イベントは残す。
    public static func suppressesPendingEvent(payload: SyncPayload, epoch: Date) -> Bool {
        switch payload {
        case .trip(let dto):
            return !dto.isLogicallyDeleted && dto.updatedAt <= epoch
        case .hit(let dto):
            return !dto.isLogicallyDeleted && dto.updatedAt <= epoch
        case .species, .place, .field, .deletionEpoch:
            return false
        }
    }
}

import Foundation

/// 同期イベントのペイロード: 変更されたレコード1件のスナップショット全体。
///
/// 差分ではなくレコード単位の upsert とすることで、到着順序への依存をなくす
/// （技術設計書 §3.2）。Undo・リリース切替・論理削除もすべて
/// 「そのレコードの新しいスナップショット」として同じ形で流れる。
public enum SyncPayload: Codable, Sendable, Equatable {
    case trip(TripDTO)
    case hit(HitDTO)
    case species(SpeciesDTO)
    case place(PlaceDTO)
    case field(FieldDTO)
    /// 全データ削除の世代通知（重大-2 対応。`DeletionEpoch.swift` 参照）。
    /// レコードではなく「削除が起きた事実」そのものを運ぶ特殊なペイロード。
    case deletionEpoch(DeletionEpochDTO)

    /// 対象レコードの ID。
    public var recordID: UUID {
        switch self {
        case .trip(let dto): return dto.id
        case .hit(let dto): return dto.id
        case .species(let dto): return dto.id
        case .place(let dto): return dto.id
        case .field(let dto): return dto.id
        case .deletionEpoch: return DeletionEpochDTO.recordID
        }
    }

    /// 対象レコードの更新時刻（最終更新優先の判定キー。§3.5）。
    public var recordUpdatedAt: Date {
        switch self {
        case .trip(let dto): return dto.updatedAt
        case .hit(let dto): return dto.updatedAt
        case .species(let dto): return dto.updatedAt
        case .place(let dto): return dto.updatedAt
        case .field(let dto): return dto.updatedAt
        case .deletionEpoch(let dto): return dto.deletedAt
        }
    }

    /// 対象レコードが論理削除状態かどうか。
    public var isLogicallyDeleted: Bool {
        switch self {
        case .trip(let dto): return dto.isLogicallyDeleted
        case .hit(let dto): return dto.isLogicallyDeleted
        case .species(let dto): return dto.isLogicallyDeleted
        case .place(let dto): return dto.isLogicallyDeleted
        case .field(let dto): return dto.isLogicallyDeleted
        case .deletionEpoch: return false
        }
    }
}

/// 同期イベント1件（`transferUserInfo` で送る単位）。
public struct SyncEvent: Codable, Sendable, Equatable, Identifiable {
    /// イベント自体の ID（重複検出・ack の対応付け用）。
    public var id: UUID
    public var payload: SyncPayload
    /// 送信元デバイスの識別子（診断用。マージ判定には使わない）。
    public var sourceDeviceID: String
    /// イベント生成時刻（診断用。マージ判定はレコードの `updatedAt` で行う）。
    public var sentAt: Date
    /// 送信時点で送信側が保留中（未 ack）のレコード集合（レビュー 2-2 対応）。
    ///
    /// 受信側は ack の印をこの集合との積集合に絞って返すことで、累積 ack が
    /// 無制限に肥大するのを防ぐ。nil は「集合が申告されていない」（旧形式の
    /// イベント等）ことを表し、その場合の受信側は上限付きの全印で応答する。
    /// 空配列は「保留なし」の申告であり、nil とは意味が異なる。
    public var pendingRecordIDs: [UUID]?

    public init(
        id: UUID = UUID(),
        payload: SyncPayload,
        sourceDeviceID: String,
        sentAt: Date = Date(),
        pendingRecordIDs: [UUID]? = nil
    ) {
        self.id = id
        self.payload = payload
        self.sourceDeviceID = sourceDeviceID
        self.sentAt = sentAt
        self.pendingRecordIDs = pendingRecordIDs
    }

    public var recordID: UUID { payload.recordID }
    public var recordUpdatedAt: Date { payload.recordUpdatedAt }
}

/// 受信側が「そのレコードを、この更新時刻まで適用済み」と申告する印。
public struct SyncedRecordMark: Codable, Sendable, Equatable {
    public var recordID: UUID
    public var updatedAt: Date

    public init(recordID: UUID, updatedAt: Date) {
        self.recordID = recordID
        self.updatedAt = updatedAt
    }
}

/// 同期確認（ack）。受信側 → 送信側へ `updateApplicationContext` で返す（§3.2）。
///
/// applicationContext は「最新の値で上書きされる単一コンテキスト」なので、
/// ack は **累積**（受信側が適用済みの全レコードの印）として送る。
/// 送信側は、自側の未送信イベントのうち印でカバーされたものを完了扱いにする。
public struct SyncAck: Codable, Sendable, Equatable {
    public var marks: [SyncedRecordMark]
    public var generatedAt: Date

    public init(marks: [SyncedRecordMark], generatedAt: Date = Date()) {
        self.marks = marks
        self.generatedAt = generatedAt
    }

    /// 指定レコードについて、受信側が適用済みの最新 updatedAt（なければ nil）。
    public func appliedUpdatedAt(for recordID: UUID) -> Date? {
        marks.filter { $0.recordID == recordID }.map(\.updatedAt).max()
    }
}

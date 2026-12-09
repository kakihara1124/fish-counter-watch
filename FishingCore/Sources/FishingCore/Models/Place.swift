import Foundation
import SwiftData

/// 場所マスタ（名前つき場所）。技術設計書 §2.5。
///
/// 場所名は釣行開始時には付けず、後から iPhone の履歴詳細で付ける（M7b）。
@Model
public final class Place {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var isLogicallyDeleted: Bool = false
    public var schemaVersion: Int = 1

    /// ユーザーが後付けした場所名。
    public var name: String = ""
    /// その場所を初めて付けた釣行の座標を代表点として保持する（最寄り判定・将来の地図用）。
    /// 座標は端末内のみで、外部送信しない。
    public var latitude: Double? = nil
    public var longitude: Double? = nil

    public init(
        id: UUID = UUID(),
        name: String,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }
}

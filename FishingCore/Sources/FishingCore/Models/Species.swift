import Foundation
import SwiftData

/// 魚種マスタ。技術設計書 §2.4。編集（追加・改名・削除）は iPhone 側の責務。
///
/// 改名は `name` の変更だけで全履歴に反映される（Hit は ID 参照のため）。
/// 論理削除してもレコード自体は残るため、過去 Hit の表示名は常に解決可能。
@Model
public final class Species {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var isLogicallyDeleted: Bool = false
    public var schemaVersion: Int = 1

    /// 表示名。
    public var name: String = ""
    /// 手動並び替え用。ただし既定の表示順は「使用頻度順（累計ヒット数降順）」で、
    /// これは集計で導出する（要件定義の決定）。設定で 50 音順にも切替可。
    public var sortOrder: Int = 0
    /// どの地域プリセット由来か（例: "jp"）。プリセット再配布時の重複防止用。
    /// ユーザーが自分で追加した魚種は nil。
    public var regionPresetID: String? = nil

    public init(
        id: UUID = UUID(),
        name: String,
        sortOrder: Int = 0,
        regionPresetID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.regionPresetID = regionPresetID
    }
}

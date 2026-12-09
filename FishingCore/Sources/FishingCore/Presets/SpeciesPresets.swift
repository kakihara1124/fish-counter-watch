import Foundation

/// 地域プリセットの1魚種分の定義（初期投入データ）。
///
/// プリセットは「初期投入データ」であって特別な型は作らない（技術設計書 §2.4）。
/// 投入はリポジトリ層がこの定義から `Species` を生成して行う。
public struct SpeciesPresetItem: Sendable, Equatable {
    public let name: String
    public let sortOrder: Int

    public init(name: String, sortOrder: Int) {
        self.name = name
        self.sortOrder = sortOrder
    }
}

/// 地域別・初期魚種プリセット。
public enum SpeciesPresets {

    /// 日本プリセットの識別子（Species.regionPresetID に入る値）。
    public static let japanRegionID = "jp"

    /// 日本の初期魚種 18 種（要件定義書の記載順）。
    public static let japan: [SpeciesPresetItem] = [
        "サワラ", "アジ", "メバル", "トラウト", "タイ", "イカ",
        "ブリ", "ヒラメ", "タチウオ", "シーバス", "クロダイ", "カワハギ",
        "カサゴ", "キス", "マゴチ", "ホウボウ", "サバ", "イシダイ"
    ].enumerated().map { index, name in
        SpeciesPresetItem(name: name, sortOrder: index)
    }

    /// プリセットから Species モデルを生成する。
    /// 既に同名・同プリセット由来の魚種が存在する場合は重複投入しないこと
    /// （重複チェックはリポジトリ層の責務）。
    public static func makeSpecies(from items: [SpeciesPresetItem], regionPresetID: String) -> [Species] {
        items.map { item in
            Species(name: item.name, sortOrder: item.sortOrder, regionPresetID: regionPresetID)
        }
    }

    /// 日本プリセットの Species 群を生成する便利関数。
    public static func makeJapanSpecies() -> [Species] {
        makeSpecies(from: japan, regionPresetID: japanRegionID)
    }
}

import Foundation

/// フィールドプリセットの1件分の定義（初期投入データ）。
///
/// プリセットは「初期投入データ」であって特別な型は作らない
/// （魚種プリセット `SpeciesPresetItem` と同形式）。
/// 投入はリポジトリ層がこの定義から `Field` を生成して行う。
public struct FieldPresetItem: Sendable, Equatable {
    public let name: String
    public let sortOrder: Int
    /// 潮分析用の種別マッピング。
    public let kind: TripKind

    public init(name: String, sortOrder: Int, kind: TripKind) {
        self.name = name
        self.sortOrder = sortOrder
        self.kind = kind
    }
}

/// フィールド（釣り場の種類）の初期プリセット。
public enum FieldPresets {

    /// 日本プリセットのグループ識別子（Field.presetID に入る値）。
    public static let japanGroupID = "jp-fields"

    /// 日本の初期フィールド 4 種（実機フィードバック項目12）。
    ///
    /// kind の対応: 堤防・磯は岸釣り（shore）、船は boat、
    /// 管理釣り場は pond（潮分析から除外される種別）。
    public static let japan: [FieldPresetItem] = [
        FieldPresetItem(name: "堤防", sortOrder: 0, kind: .shore),
        FieldPresetItem(name: "船", sortOrder: 1, kind: .boat),
        FieldPresetItem(name: "磯", sortOrder: 2, kind: .shore),
        FieldPresetItem(name: "管理釣り場", sortOrder: 3, kind: .pond),
    ]

    /// プリセットから Field モデルを生成する。
    /// 既に同名のフィールドが存在する場合は重複投入しないこと
    /// （重複チェックはリポジトリ層の責務）。
    public static func makeFields(from items: [FieldPresetItem], presetID: String) -> [Field] {
        items.map { item in
            Field(name: item.name, sortOrder: item.sortOrder, presetID: presetID, kind: item.kind)
        }
    }

    /// 日本プリセットの Field 群を生成する便利関数。
    public static func makeJapanFields() -> [Field] {
        makeFields(from: japan, presetID: japanGroupID)
    }
}

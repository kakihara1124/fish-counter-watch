import Foundation
import SwiftData

/// フィールドマスタ（釣り場の種類: 堤防・船・磯・管理釣り場など）。
/// 実機フィードバック項目12（2026-12-12）で追加。魚種マスタ（`Species`）と
/// 同じ作り: 編集（追加・改名・削除）は iPhone 側の責務で、Watch は
/// 釣行開始時に選んで `Trip.fieldID` に保存する。
///
/// `Place`（名前つき場所・後付け）とは別概念。Place が「どの場所か」を
/// 表すのに対し、Field は「どんな釣り場か」の分類を表す。
///
/// 改名は `name` の変更だけで全履歴に反映される（Trip は ID 参照のため）。
/// 論理削除してもレコード自体は残るため、過去 Trip の表示名は常に解決可能。
@Model
public final class Field {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var isLogicallyDeleted: Bool = false
    public var schemaVersion: Int = 1

    /// 表示名。
    public var name: String = ""
    /// 表示順（昇順）。プリセットは定義順、ユーザー追加は末尾に付く。
    public var sortOrder: Int = 0
    /// どのプリセット由来か（例: "jp-fields"）。プリセット再配布時の
    /// 重複防止用。ユーザーが自分で追加したフィールドは nil。
    public var presetID: String? = nil
    /// 潮分析用の種別マッピング（`TripKind`）。
    ///
    /// Field は自由に追加できる分類だが、潮分析では管理釣り場（pond）を
    /// 除外する必要があるため、プリセットには対応する TripKind を持たせる。
    /// ユーザー追加のフィールドは nil（＝種別マッピングなし）。
    /// kind を持つフィールドが釣行に割り当てられると、Trip の `kind` は
    /// その kind に追随する（開始時は Watch 開始処理、事後は
    /// `TripRepository.setTripField`。項目27で釣行詳細の種別セグメントを
    /// 削除し、種別はフィールド側から決まる形に一本化した）。
    /// kind を持たないフィールドへの付け替え・未設定化では Trip の
    /// `kind` は変わらない（その場合は Trip 自身の `kind` が正のまま）。
    public var kind: TripKind? = nil

    public init(
        id: UUID = UUID(),
        name: String,
        sortOrder: Int = 0,
        presetID: String? = nil,
        kind: TripKind? = nil
    ) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.presetID = presetID
        self.kind = kind
    }
}

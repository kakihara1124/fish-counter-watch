import Foundation

/// Undo の対象選定（技術設計書 §2.6）。
///
/// Undo は「最後の有効 Hit への論理削除」として実装する。
/// ここで言う「最後」は魚種を問わない。魚種切替直後の Undo でも、
/// 直前に数えた魚種（＝最後のヒット）が減るのが正しい意味論（要件定義の決定）。
///
/// 注意: このモジュールは「どの Hit が対象か」を返すだけであり、
/// 実際の論理削除（対象の `isLogicallyDeleted = true`、`updatedAt` の更新、SwiftData の save、
/// 同期イベントの発行）は **リポジトリ層の責務** とする。
/// 論理削除で実装する理由:
/// 1. 同期先で「追加」と「取消」が順序不同で届いても結果が一致する
/// 2. 誤 Undo の復旧余地を残せる
public enum Undo {

    /// Undo 対象となる「最後の有効 Hit」を返す。対象がなければ nil。
    ///
    /// 並びの基準は `caughtAt` の最大値。同刻の場合は `createdAt`、
    /// それも同値なら `id` の文字列表現で安定させる（決定的な結果にするため）。
    public static func target(in hits: [Hit]) -> Hit? {
        CatchStats.validHits(hits).max { lhs, rhs in
            if lhs.caughtAt != rhs.caughtAt { return lhs.caughtAt < rhs.caughtAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

import Foundation

/// リポジトリ層の状態検証エラー（レビュー 1-5 対応）。
///
/// 従来は「削除済み・終了済みの Trip へも Hit を作れてしまう」状態で、
/// 呼び出し側の規律に全面依存していた。リポジトリ側で担保する境界を
/// 型として明示し、UI 側はこのエラーを見て案内を出す。
public enum RepositoryError: Error, Equatable {
    /// 指定された Trip が存在しない。
    case tripNotFound(UUID)
    /// 指定された Trip は論理削除済み。
    case tripDeleted(UUID)
    /// 指定された Trip は進行中ではない（終了済み等）。
    /// 事後追加（origin.manual）はこの限りではない。
    case tripNotActive(UUID)
}

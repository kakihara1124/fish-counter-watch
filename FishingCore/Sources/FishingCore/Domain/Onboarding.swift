import Foundation

/// 初回案内（オンボーディング）の完了状態を保持する小さなストア。
///
/// 保持先は UserDefaults（注入可能）。`FirstLaunchStore` と同じく、
/// ストレージを差し替えられる形にして単体テストで検証できるようにする。
/// キーは版数付き（`onboarding.completed.v1`）にし、案内の内容を
/// 大きく作り替えたら版を上げて再表示できる余地を残す。
public final class OnboardingStore {
    /// UserDefaults のキー。
    public static let key = "onboarding.completed.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 初回案内を完了（またはスキップ）済みかどうか。既定は未完了。
    public var isCompleted: Bool {
        defaults.bool(forKey: Self.key)
    }

    /// 完了として記録する（「はじめる」／「スキップ」のどちらでも呼ぶ）。
    public func markCompleted() {
        defaults.set(true, forKey: Self.key)
    }

    /// 完了状態を戻す（テスト・検証用。通常の画面からは呼ばない）。
    public func reset() {
        defaults.removeObject(forKey: Self.key)
    }
}

/// 初回案内を出すかどうかの判定（純関数）。
///
/// 画面側（ContentView）は起動引数の DEBUG 上書きだけを担い、フラグに
/// 関する判定はここに集約して単体テストで固定する（中-2 対応）。
/// 既存ユーザー（アップグレード前から使っていた端末＝初回起動日が
/// 既に記録済み）には、文字どおりの初回ではないため案内を出さない
/// （中-3 対応。呼び出し側は未完了でも既存ユーザーなら完了扱いに寄せる）。
public enum OnboardingGate {

    /// - Parameters:
    ///   - isCompleted: 初回案内の完了フラグ（`OnboardingStore.isCompleted`）。
    ///   - hasExistingFirstLaunchDate: 初回起動日が既に記録済みかどうか
    ///     （`FirstLaunchStore.existingFirstLaunchDate() != nil`）。
    /// - Returns: 初回案内を表示するなら true。
    public static func shouldShow(
        isCompleted: Bool,
        hasExistingFirstLaunchDate: Bool
    ) -> Bool {
        !isCompleted && !hasExistingFirstLaunchDate
    }
}

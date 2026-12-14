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

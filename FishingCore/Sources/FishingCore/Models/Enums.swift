import Foundation

/// 釣行の状態（技術設計書 §2.2）。
/// `endedAt` と冗長だが、起動時の「進行中 Trip の復元」判定を単純にするため保持する。
public enum TripState: String, Codable, Sendable, CaseIterable {
    case active
    case finished
}

/// 釣行の種別（技術設計書 §2.2）。
/// 管理釣り場（pond）は潮分析から除外するため、必須属性として持つ。
public enum TripKind: String, Codable, Sendable, CaseIterable {
    case boat   // 船
    case shore  // 堤防・岸
    case pond   // 管理釣り場
}

/// ヒットの発生元（技術設計書 §2.3）。
public enum HitOrigin: String, Codable, Sendable, CaseIterable {
    case watch   // Watch の +1
    case phone   // iPhone 側での記録
    case manual  // 事後追加（押し忘れ修正）
}

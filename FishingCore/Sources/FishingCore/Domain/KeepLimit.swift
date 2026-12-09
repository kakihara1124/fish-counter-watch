import Foundation

/// キープ上限に対する状態（技術設計書 §2.3、要件定義の決定事項B）。
///
/// 上限は「キープ数」基準で判定する。総数（リリース込み）では判定しない。
public enum KeepLimitStatus: String, Codable, Sendable, Equatable {
    /// 上限が設定されていない（OFF）。
    case noLimit
    /// 上限未満（接近域にも入っていない）。
    case under
    /// 接近（上限の 80% 以上、上限未満）。プロトタイプの進捗バーの色変化点と一致。
    case approaching
    /// 到達（キープ数が上限以上）。
    case reached
}

public enum KeepLimit {

    /// 接近と判定する割合（80%）。
    public static let approachingRatio: Double = 0.8

    /// キープ数と上限から状態を判定する純粋関数。
    /// - Parameters:
    ///   - keptCount: 現在のキープ数（リリースを除いた数）
    ///   - limit: キープ上限。nil なら常に `.noLimit`
    public static func status(keptCount: Int, limit: Int?) -> KeepLimitStatus {
        guard let limit, limit > 0 else { return .noLimit }
        if keptCount >= limit { return .reached }
        if Double(keptCount) >= Double(limit) * approachingRatio { return .approaching }
        return .under
    }

    /// 釣行の Hit 群と上限から直接判定する便利関数。
    public static func status(hits: [Hit], limit: Int?) -> KeepLimitStatus {
        status(keptCount: CatchStats.keptCount(hits), limit: limit)
    }

    /// 上限までの残りキープ数。制限なしなら nil、到達済みなら 0。
    public static func remaining(keptCount: Int, limit: Int?) -> Int? {
        guard let limit, limit > 0 else { return nil }
        return max(0, limit - keptCount)
    }
}

import Foundation

/// 10 匹ごとの節目フィードバック（S4）の判定。
///
/// 節目は「魚種ごと」に判定する（要件定義・プロトタイプ準拠）。
/// 総数ではなく、その魚種のカウントが 10 の倍数に到達したときだけが節目。
public enum Milestone {

    /// 節間の間隔（10 匹）。
    public static let interval: Int = 10

    /// 指定した魚種カウントが節目にちょうど到達しているか。
    /// - Parameter speciesCount: その魚種の現在の数（+1 した直後の値）
    public static func isMilestone(speciesCount: Int) -> Bool {
        speciesCount > 0 && speciesCount % interval == 0
    }

    /// Hit 群の中で、指定魚種が節目に到達しているか。
    public static func isMilestone(_ hits: [Hit], forSpecies speciesID: UUID) -> Bool {
        isMilestone(speciesCount: CatchStats.count(hits, forSpecies: speciesID))
    }

    /// 次の節目までの残り匹数。ちょうど節目上なら次の節目までの `interval` を返す。
    public static func remainingToNext(speciesCount: Int) -> Int {
        let remainder = speciesCount % interval
        return remainder == 0 ? interval : interval - remainder
    }
}

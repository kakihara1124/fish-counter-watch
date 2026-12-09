import Foundation

/// カウント集計の純粋関数群。
///
/// すべて「論理削除されていない Hit」だけを対象とする。
/// カウントの意味論（要件定義の決定事項）:
/// - 総数 = 上がった数（ネットイン／船に上がった瞬間に +1）。リリースした魚も含む
/// - カウンターの主表示は「いまの魚種」の数で、魚種ごとに 0 から数える（他魚種の数は保持される）
/// - キープ数 = リリースを除いた数。キープ上限の母数はこちら
public enum CatchStats {

    /// 有効な（論理削除されていない）Hit だけを返す。
    public static func validHits(_ hits: [Hit]) -> [Hit] {
        hits.filter { !$0.isLogicallyDeleted }
    }

    /// 総数（上がった数）。リリース分も含む。
    public static func totalCount(_ hits: [Hit]) -> Int {
        validHits(hits).count
    }

    /// 魚種別カウント。キーは speciesID。
    /// 魚種切替時に「その魚種は 0 から」が成立するのは、この集計が魚種単位だからである。
    public static func countBySpecies(_ hits: [Hit]) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for hit in validHits(hits) {
            result[hit.speciesID, default: 0] += 1
        }
        return result
    }

    /// 指定魚種の数（カウンター主表示用）。記録がなければ 0。
    public static func count(_ hits: [Hit], forSpecies speciesID: UUID) -> Int {
        countBySpecies(hits)[speciesID] ?? 0
    }

    /// キープ数（全体）。上限判定の母数。
    public static func keptCount(_ hits: [Hit]) -> Int {
        validHits(hits).filter { $0.isKept }.count
    }

    /// 指定魚種のキープ数。
    public static func keptCount(_ hits: [Hit], forSpecies speciesID: UUID) -> Int {
        validHits(hits).filter { $0.isKept && $0.speciesID == speciesID }.count
    }

    /// リリース数（全体）。
    public static func releasedCount(_ hits: [Hit]) -> Int {
        validHits(hits).filter { !$0.isKept }.count
    }
}

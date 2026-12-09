import Foundation

/// 魚種リストの並び順（要件定義の決定）。
public enum SpeciesSortMode: String, Codable, Sendable, CaseIterable {
    /// 使用頻度順（累計ヒット数の多い順）。既定。
    case frequency
    /// 50 音順。
    case name
    /// マスタの sortOrder（手動並び）。
    case manual
}

public enum SpeciesOrdering {

    /// 魚種リストを並び替える純粋関数。
    /// - Parameters:
    ///   - species: 対象の魚種（論理削除済みは呼び出し側で除外してもよいが、ここでも除外する）
    ///   - counts: speciesID → 累計ヒット数（`CatchStats.countBySpecies` の結果）
    ///   - mode: 並び順モード
    ///
    /// 頻度順の同数タイブレークは sortOrder → 名前の順で安定させる。
    public static func sorted(
        _ species: [Species],
        counts: [UUID: Int],
        mode: SpeciesSortMode
    ) -> [Species] {
        let valid = species.filter { !$0.isLogicallyDeleted }
        switch mode {
        case .frequency:
            return valid.sorted { lhs, rhs in
                let lc = counts[lhs.id] ?? 0
                let rc = counts[rhs.id] ?? 0
                if lc != rc { return lc > rc }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .name:
            return valid.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        case .manual:
            return valid.sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }
}

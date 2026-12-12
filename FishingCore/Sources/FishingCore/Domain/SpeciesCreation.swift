import Foundation

/// Watch の魚種リストからその場で魚種を作成したときの遷移元。
///
/// 作成画面（SpeciesCreateView）は開始前の本命選択（W1B）と釣行中の
/// 魚種切替（W3）の両方のリストから開けるため、作成後の動作は
/// どちらから来たかで変わる。
public enum SpeciesCreationOrigin: Equatable, Sendable {
    /// 開始前の選択（W1B 本命選択）から。
    case startSelection
    /// 釣行中の切替（W3 魚種切替）から。
    case switching
}

/// 魚種を作成した直後の動作。
public enum SpeciesCreationOutcome: Equatable, Sendable {
    /// 作成した魚種を選択して進む（開始前なら本命に設定、釣行中なら現在魚種に切替）。
    case selectCreatedSpecies
    /// 選択せず遷移元のリストへ戻る（作成のみ。魚種はリストに現れる）。
    case returnToListOnly
}

/// 魚種のその場作成後の分岐規則（純粋関数）。
///
/// 作成自体は全プランで可能（魚種マスタの編集はフリーでも可）だが、
/// フリー釣行中は本命以外の魚種がプランでロックされ選択できないため、
/// その場合は作成だけ行って一覧へ戻す（作成した魚種はロック行として
/// 一覧に出る）。開始前はロックの概念が無いため、常に選択して進む。
public enum SpeciesCreationDecision {

    /// 作成後の動作を決める純粋関数。
    /// - Parameters:
    ///   - origin: 作成画面の遷移元
    ///   - isPlanLocked: 作成した魚種がプランでロックされるか
    ///     （開始前では意味を持たず、結果に影響しない）
    public static func outcome(
        origin: SpeciesCreationOrigin,
        isPlanLocked: Bool
    ) -> SpeciesCreationOutcome {
        switch origin {
        case .startSelection:
            return .selectCreatedSpecies
        case .switching:
            return isPlanLocked ? .returnToListOnly : .selectCreatedSpecies
        }
    }
}

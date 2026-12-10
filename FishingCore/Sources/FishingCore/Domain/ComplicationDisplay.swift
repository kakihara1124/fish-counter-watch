import Foundation

/// Watch アプリと Widget Extension（W0 コンプリケーション）のデータ共有の定数。
///
/// ## 共有方式と正直な制約（2026-12-10 実装時点）
///
/// - Watch アプリは、釣行データが変わるたびに `ComplicationDisplay` で表示値を
///   決め、`ComplicationDisplayData` を JSON 化して App Group の
///   UserDefaults（suiteName = `groupIdentifier`）へ書く。Widget はそれを読む。
/// - App Group は **署名・プロビジョニングが実効化されて初めて共有が成立する**。
///   開発者登録・自動署名が未確定の CI ビルド（CODE_SIGNING_ALLOWED=NO）では
///   entitlements が付いていても suite は端末上で共有されず、Widget は
///   フォールバック表示（0匹／「釣行なし」）になる。コードはその状態でも
///   クラッシュせず、実データが読めない場合の表示を別途用意してある。
/// - SwiftData ストア自体は App Group へ移していない（ストア位置の変更は
///   既存データの移行問題になるため）。共有するのは表示値の小さな
///   スナップショットだけに絞り、Widget は DB を開かない。
public enum ComplicationSharing {
    /// App Group 識別子。Watch アプリと Widget Extension の両方の
    /// entitlements（com.apple.security.application-groups）に同じ値を宣言する。
    public static let groupIdentifier = "group.com.kakihara1124.fishcounterwatch"
    /// スナップショット JSON の保存キー。
    public static let snapshotKey = "complication.snapshot.v1"
}

/// W0 コンプリケーションの表示値（技術設計書 §3.4 / IA の W0）。
///
/// 主表示は「現在の魚種の数」、総数はサブ表示。Widget UI はこの値を
/// そのまま描くだけの薄い層にし、値の決定は全て `ComplicationDisplay` に寄せる。
/// Codable なのは App Group 経由の受け渡し（JSON）に使うため。
public struct ComplicationDisplayData: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// 釣行中。主表示は現在魚種の数。
        case active
        /// 釣行はしていないが、直近の終了済み釣行がある。主表示はその釣行の
        /// 最多魚種の数（総数はサブ表示）。
        case lastTrip
        /// 釣行データが無い（初回・全削除後・スナップショット未受信）。
        case empty
    }

    public var kind: Kind
    /// 主表示の魚種名。`empty` のときは nil。
    public var speciesName: String?
    /// 主表示の数（現在魚種の数。`lastTrip` では最多魚種の数）。
    public var currentCount: Int
    /// 総数（サブ表示用）。
    public var totalCount: Int

    public init(kind: Kind, speciesName: String?, currentCount: Int, totalCount: Int) {
        self.kind = kind
        self.speciesName = speciesName
        self.currentCount = currentCount
        self.totalCount = totalCount
    }

    /// データが読めないときのフォールバック表示値。
    public static let fallback = ComplicationDisplayData(
        kind: .empty, speciesName: nil, currentCount: 0, totalCount: 0
    )

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decoded(from data: Data) -> ComplicationDisplayData? {
        try? JSONDecoder().decode(ComplicationDisplayData.self, from: data)
    }
}

/// コンプリケーション表示値の決定（純粋関数）。
///
/// 対象選定の規則:
/// - 進行中 Trip があれば、それとその有効 Hit だけから決める。
///   現在魚種は Trip の `currentSpeciesID` を正とし、未設定の場合のみ
///   最後の有効 Hit の魚種にフォールバックする（リポジトリの復元規則と一致）。
/// - 進行中が無ければ、直近の終了済み Trip（開始が最も新しいもの）と
///   その有効 Hit から決める。主表示の魚種は最多の魚種（同数は名前順で決定的に）。
/// - どちらも無ければ `empty`（0匹）。
/// - 論理削除済みの Hit は数えない。削除済み Trip・存在しない Trip に属する
///   Hit は、呼び出し側が `allValidHits()` 規約で渡す前提だが、本関数も
///   「渡された Hit はその Trip のもの」という前提で tripID が一致するものだけ数える
///   （孤児データの混入で数が膨らまないための防御）。
public enum ComplicationDisplay {

    public static func make(
        activeTrip: Trip?,
        activeHits: [Hit],
        lastFinishedTrip: Trip?,
        lastFinishedHits: [Hit],
        speciesName: (UUID) -> String?
    ) -> ComplicationDisplayData {
        if let trip = activeTrip {
            let hits = validHits(activeHits, tripID: trip.id)
            let total = hits.count
            let currentID = trip.currentSpeciesID ?? Undo.target(in: hits)?.speciesID
            guard let currentID else {
                return ComplicationDisplayData(
                    kind: .active, speciesName: nil, currentCount: 0, totalCount: total
                )
            }
            return ComplicationDisplayData(
                kind: .active,
                speciesName: speciesName(currentID),
                currentCount: CatchStats.count(hits, forSpecies: currentID),
                totalCount: total
            )
        }
        if let trip = lastFinishedTrip {
            let hits = validHits(lastFinishedHits, tripID: trip.id)
            let total = hits.count
            guard total > 0 else {
                return ComplicationDisplayData(
                    kind: .lastTrip, speciesName: nil, currentCount: 0, totalCount: 0
                )
            }
            let counts = CatchStats.countBySpecies(hits)
            // 最多魚種を決定的に選ぶ（数が多い順、同数は魚種名の昇順、最後に ID）。
            let top = counts.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                let lName = speciesName(lhs.key) ?? ""
                let rName = speciesName(rhs.key) ?? ""
                if lName != rName { return lName > rName }
                return lhs.key.uuidString > rhs.key.uuidString
            }
            guard let top else {
                return ComplicationDisplayData(
                    kind: .lastTrip, speciesName: nil, currentCount: 0, totalCount: total
                )
            }
            return ComplicationDisplayData(
                kind: .lastTrip,
                speciesName: speciesName(top.key),
                currentCount: top.value,
                totalCount: total
            )
        }
        return .fallback
    }

    /// その Trip に属する有効 Hit だけに絞る（論理削除・孤児データを除外）。
    private static func validHits(_ hits: [Hit], tripID: UUID) -> [Hit] {
        CatchStats.validHits(hits).filter { $0.tripID == tripID }
    }
}

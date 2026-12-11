import SwiftUI

/// iPhone 画面用のカラーパレット（visual-design-v1「深海の紺×緑」）。
///
/// 色は 緑／琥珀／赤 の3系統を基本とし、青は潮関連の表示にだけ使う
/// （AI感除去の5修正：色系統の統一）。
///
/// 2026-12-12 の E案（現行進化）適用で、色の階段をやめた:
/// 地（bg）に対して面（surface）は一段だけに絞り、区切りは面の段差では
/// なく 1px の罫線（border）で作る。緑は「押せるもの・選択中」の役割に
/// 固定し、注意・危険は差し色より彩度を落として弱くする
/// （design-ai-feel-analysis.md の原則 3・4）。
enum PhonePalette {
    /// アプリ全体の背景（深海の紺）。
    static let bg = Color(fcHex: 0x0D1420)
    /// カード・リスト行の面（地との段差は最小限にし、罫線と併用する）。
    static let surface = Color(fcHex: 0x131E2E)
    /// バーの溝・セグメントの器など、面の中の最小限の区画。
    static let surfaceRaised = Color(fcHex: 0x1A2A44)
    /// 境界線（区切りの主役）。
    static let border = Color(fcHex: 0x1F3049)
    /// 主テキスト。
    static let text = Color(fcHex: 0xE8EEF6)
    /// 補助テキスト。
    static let textSub = Color(fcHex: 0x93A5BB)
    /// 魚種名などの強調（薄い緑）。
    static let accent = Color(fcHex: 0x7FD4A8)
    /// 主アクション・バーの緑（単色フラット。押せるもの・選択中だけに使う）。
    static let action = Color(fcHex: 0x2FBF71)
    /// 注意（上限接近。差し色より弱く）。
    static let warn = Color(fcHex: 0xD9A441)
    /// 危険（上限到達・削除。差し色より弱く）。
    static let danger = Color(fcHex: 0xE5484D)
    /// 潮関連のみに使う青。
    static let tide = Color(fcHex: 0x409CFF)
}

/// 横バーの1行（分析画面用）。バーは単色フラット、装飾グラデーションなし
/// （AI感除去の5修正：バーは単色フラット／ピルチップ禁止）。
struct FlatBarRow: View {
    let label: String
    let value: Int
    let maxValue: Int
    var color: Color = PhonePalette.action
    /// 値の後ろに添える補助表記（例: "38%" や "3回"）。
    var trailing: String? = nil
    /// 値の表示文字列そのもの（例: "16匹"）。
    /// 指定した場合は `value` の数字の代わりにこれを出し、`trailing`
    /// （例: "80%" や "3回"）があればその後ろに併記する
    /// （分析画面は単位付きの素直な数字にする方針。2026-12-12 ユーザー指示）。
    var valueText: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(PhoneType.barLabel)
                .tracking(PhoneType.barLabelTracking)
                .foregroundStyle(PhonePalette.text)
                .frame(width: 76, alignment: .leading)
                .lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(PhonePalette.surfaceRaised)
                    Rectangle()
                        .fill(color)
                        .frame(width: barWidth(in: geo.size.width))
                }
            }
            .frame(height: 10)
            HStack(spacing: 4) {
                if let valueText {
                    Text(valueText)
                        .font(PhoneType.barValue)
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.text)
                } else {
                    Text("\(value)")
                        .font(PhoneType.barValue)
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.text)
                }
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 11))
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
            .frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    private func barWidth(in total: CGFloat) -> CGFloat {
        guard maxValue > 0, value > 0 else { return 0 }
        return total * CGFloat(value) / CGFloat(maxValue)
    }
}

/// カードの見た目を付ける修飾子。ホーム画面のカード用。
/// E案（2026-12-12）: 角丸は小さく（8px）、面には 1px の罫線を付けて
/// 「浮いた箱」ではなく「線で区切られた面」にする。カードは1層までで、
/// 中に別のカードを入れない（区切りは罫線か余白）。
struct PhoneCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(PhonePalette.border, lineWidth: 1)
            )
    }
}

extension View {
    func phoneCard() -> some View {
        modifier(PhoneCard())
    }

    /// List の行を深海テーマに寄せる（行の面色＋区切り色＋背景透過）。
    func phoneListRow() -> some View {
        self
            .listRowBackground(PhonePalette.surface)
            .listRowSeparatorTint(PhonePalette.border)
    }
}

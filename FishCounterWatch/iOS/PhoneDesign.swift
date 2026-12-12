import SwiftUI

/// iPhone 画面用のカラーパレット（visual-design-v1「夜の海 ― NIGHT SEA」）。
///
/// 2026-12-12 にユーザーが配色案8「夜の海」を決定し、旧パレット
/// （深海の紺×緑）から差し替えた。由来は月明かりの夜の海:
/// 地はグレーが勝つ青灰でほぼ無彩色に寄せ、差し色は月光の銀青を
/// 1色だけ置く。潮グラフの色は主役から降ろした静かな機能色。
/// 状態色（接近=琥珀／到達=赤）は意味固定の機能色として維持し、
/// 夜間モードは赤系のみの原則も維持する。
///
/// E案（現行進化）の形は不変: 地（bg）に対して面（surface）は一段
/// だけに絞り、区切りは面の段差ではなく 1px の罫線（border）で作る。
/// 差し色は「押せるもの・選択中」の役割に固定する
/// （design-ai-feel-analysis.md の原則 3・4）。
enum PhonePalette {
    /// アプリ全体の背景（夜の海の青灰）。
    static let bg = Color(fcHex: 0x13181D)
    /// カード・リスト行の面（地との段差は最小限にし、罫線と併用する）。
    static let surface = Color(fcHex: 0x1B2229)
    /// バーの溝・セグメントの器など、面の中の最小限の区画。
    static let surfaceRaised = Color(fcHex: 0x252F37)
    /// 境界線（区切りの主役）。
    static let border = Color(fcHex: 0x303B44)
    /// 主テキスト。
    static let text = Color(fcHex: 0xEDF1F3)
    /// 補助テキスト。
    static let textSub = Color(fcHex: 0x8B97A0)
    /// 魚種名などの強調（銀青の淡色）。
    static let accent = Color(fcHex: 0xBCD6E4)
    /// 主アクション・バーの銀青（単色フラット。押せるもの・選択中だけに使う）。
    static let action = Color(fcHex: 0x7FAEC9)
    /// 注意（上限接近。意味固定の機能色）。
    static let warn = Color(fcHex: 0xE8B34B)
    /// 危険（上限到達・削除。意味固定の機能色）。
    static let danger = Color(fcHex: 0xE05244)
    /// 潮関連のみに使う静かな青緑（機能色）。
    static let tide = Color(fcHex: 0x5E7E90)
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
                        .font(PhoneType.barTrailing)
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

    /// List の行を「夜の海」テーマに寄せる（行の面色＋区切り色＋背景透過）。
    func phoneListRow() -> some View {
        self
            .listRowBackground(PhonePalette.surface)
            .listRowSeparatorTint(PhonePalette.border)
    }
}

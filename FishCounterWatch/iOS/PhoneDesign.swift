import SwiftUI

/// iPhone 画面用のカラーパレット（visual-design-v1「深海の紺×緑」）。
///
/// 値は承認済みプロトタイプ v2 と Watch 側 `WatchPalette`（通常モード）に揃える。
/// 色は 緑／琥珀／赤 の3系統を基本とし、青は潮関連の表示にだけ使う
/// （AI感除去の5修正：色系統の統一）。
enum PhonePalette {
    /// アプリ全体の背景（深海の紺）。
    static let bg = Color(fcHex: 0x0D1420)
    /// カード・リスト行の面。
    static let surface = Color(fcHex: 0x1A2A44)
    /// 面の中の区画・バーの溝。
    static let surfaceRaised = Color(fcHex: 0x22344F)
    /// 境界線。
    static let border = Color(fcHex: 0x2B3B55)
    /// 主テキスト。
    static let text = Color(fcHex: 0xE8EEF6)
    /// 補助テキスト。
    static let textSub = Color(fcHex: 0x93A5BB)
    /// 魚種名などの強調（薄い緑）。
    static let accent = Color(fcHex: 0x7FD4A8)
    /// 主アクション・バーの緑（単色フラット）。
    static let action = Color(fcHex: 0x2FBF71)
    /// 注意（上限接近）。
    static let warn = Color(fcHex: 0xFFB02E)
    /// 危険（上限到達・削除）。
    static let danger = Color(fcHex: 0xFF5A4E)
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

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 13))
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
                Text("\(value)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(PhonePalette.text)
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

/// カードの見た目（角丸14・面色）を付ける修飾子。ホーム画面のカード用。
struct PhoneCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 14))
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

    /// タブバーをデザインのサーフェス色で不透明にする。
    ///
    /// iOS 26 の浮動タブバー（Liquid Glass）は既定で背後のコンテンツが
    /// 透け、バーチャート等の色がアイコンの後ろに滲む（2026-12-10 実機ベース
    /// 確認で発覚）。`toolbarBackground` を TabView 自体に付けても iOS 26 では
    /// no-op になる既知の問題があるため、各タブのコンテンツ側に付ける。
    func tabBarOpaqueBackground() -> some View {
        self
            .toolbarBackground(PhonePalette.surface, for: .tabBar)
            .toolbarBackgroundVisibility(.visible, for: .tabBar)
            .toolbarColorScheme(.dark, for: .tabBar)
    }
}

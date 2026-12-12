import SwiftUI
import FishingCore

/// デザイントークン（visual-design-v1.md と承認済みプロトタイプ v2 の実数値）。
///
/// 色の考え方:
/// - 通常モードは配色案8「夜の海 ― NIGHT SEA」（2026-12-12 ユーザー決定）。
///   地はグレーが勝つ青灰、差し色は月光の銀青を1色だけ置く。
///   W2 の背景は状態で色が変わる（通常=深い銀青／上限接近=琥珀／
///   上限到達=赤）のが製品の個性であり、装飾ではない
/// - 夜間モードは赤系のみで構成し、青・緑の光を出さない（夜釣りで目と魚への影響を抑える）
extension Color {
    init(fcHex hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

/// Watch 画面用のカラーパレット。通常／夜間の2系統をここに集約し、
/// 各画面はパレット経由でのみ色を参照する（画面側に色の分岐を持たせない）。
struct WatchPalette {
    let isNight: Bool

    /// アプリ全体の背景（夜の海モックの Watch 地）。
    var background: Color { isNight ? Color(fcHex: 0x0D0202) : Color(fcHex: 0x11171D) }
    /// カード・リスト行の面。
    var surface: Color { isNight ? Color(fcHex: 0x1F0705) : Color(fcHex: 0x1B2229) }
    /// 面の中の区画（上限行など）。
    var surfaceRaised: Color { isNight ? Color(fcHex: 0x180504) : Color(fcHex: 0x252F37) }
    /// 選択中（現在の魚種）の行の地（銀青寄りの暗色）。
    var surfaceCurrent: Color { isNight ? Color(fcHex: 0x2A0A07) : Color(fcHex: 0x1C303D) }
    /// 境界線・選択中以外の枠。
    var border: Color { isNight ? Color(fcHex: 0x4A1712) : Color(fcHex: 0x303B44) }
    /// 主テキスト。
    var textPrimary: Color { isNight ? Color(fcHex: 0xF0D9D5) : Color(fcHex: 0xEDF1F3) }
    /// 補助テキスト。
    var textSub: Color { isNight ? Color(fcHex: 0xC98A84) : Color(fcHex: 0x8B97A0) }
    /// 魚種名などの強調（銀青の淡色／夜間は赤）。
    var accent: Color { isNight ? Color(fcHex: 0xFF6B5E) : Color(fcHex: 0xBCD6E4) }
    /// カウント数字。
    var count: Color { isNight ? Color(fcHex: 0xFF6B5E) : .white }
    /// 主アクション（開始・確定）の地。
    /// 差し色は月光の銀青1色に固定する（E案・原則4）。
    /// 変遷: 当初は「画面の緑」#1DB954 → E案で素材寄りの緑 #2FBF71 →
    /// 2026-12-12 の案8「夜の海」で銀青 #7FAEC9 に差し替え。
    var actionFill: Color { isNight ? Color(fcHex: 0x57150F) : Color(fcHex: 0x7FAEC9) }
    /// 主アクションの文字（銀青の地に載せる濃色。モックの指定値）。
    var actionText: Color { isNight ? Color(fcHex: 0xFFD9D5) : Color(fcHex: 0x0A1A26) }
    /// 差し色の銀青（進捗バー・トグル ON・選択枠）。
    var actionBright: Color { isNight ? Color(fcHex: 0xFF6B5E) : Color(fcHex: 0x7FAEC9) }
    /// 注意（上限接近・節目表示。意味固定の機能色）。
    var warn: Color { isNight ? Color(fcHex: 0xFF7A4E) : Color(fcHex: 0xE8B34B) }
    /// 危険（上限到達。意味固定の機能色）。
    var danger: Color { isNight ? Color(fcHex: 0xFF6B5E) : Color(fcHex: 0xE05244) }
    /// 下段のピルボタンの地。
    var pillFill: Color { isNight ? Color(fcHex: 0x260B09) : Color(fcHex: 0x252F37) }
    /// 下段のピルボタンの文字。
    var pillText: Color { isNight ? Color(fcHex: 0xE8A49D) : Color(fcHex: 0xD8E4EC) }
    /// Undo ボタンの地（注意系の色味）。
    var undoFill: Color { isNight ? Color(fcHex: 0x33150E) : Color(fcHex: 0x3A2C14) }
    /// ステッパーの丸ボタンの地。
    var stepperFill: Color { isNight ? Color(fcHex: 0x33120E) : Color(fcHex: 0x252F37) }
    /// 進捗バーの溝。
    var progressTrack: Color { isNight ? Color(fcHex: 0x260B09) : Color(fcHex: 0x252F37) }

    /// 上限の進捗バーの色（状態連動）。
    func progressColor(status: KeepLimitStatus) -> Color {
        switch status {
        case .reached: return danger
        case .approaching: return warn
        default: return actionBright
        }
    }

    /// W2 全体の背景色（単色・状態連動）。
    ///
    /// 変遷: 当初は +1 ボタンの矩形背景 → 2026-12-10 に「画面全体へ
    /// 溶け込ませる」ため放射グラデーションを画面全体に敷いた →
    /// 2026-12-12 の E案（原則1「光らせない」）でグラデーション自体を
    /// 廃止し、画面全体を状態色の単色にした。状態表示は色そのもので
    /// 維持する（面全体に状態色を使う方式は E案適用内容として不変）。
    /// 通常色は同日の案8「夜の海」適用で深緑 #123D21 から、差し色
    /// （月光の銀青）を落とした深い銀青 #15303E に差し替えた。
    /// 接近=暗い琥珀／到達=暗い赤は意味固定の機能色として維持。
    /// 夜間は赤系のみ。
    func plusOneBackground(status: KeepLimitStatus) -> Color {
        if isNight {
            switch status {
            case .reached:
                return Color(fcHex: 0x57150F)
            default:
                return Color(fcHex: 0x3D0A06)
            }
        }
        switch status {
        case .reached:
            return Color(fcHex: 0x57150F)
        case .approaching:
            return Color(fcHex: 0x4A3208)
        default:
            return Color(fcHex: 0x15303E)
        }
    }
}

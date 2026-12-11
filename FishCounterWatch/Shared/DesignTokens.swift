import SwiftUI
import FishingCore

/// デザイントークン（visual-design-v1.md と承認済みプロトタイプ v2 の実数値）。
///
/// 色の考え方:
/// - 通常モードは「深海の紺×緑」。+1 ボタンは状態で色が変わる
///   （通常=深緑／上限接近=琥珀／上限到達=赤）のが製品の個性であり、装飾ではない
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

    /// アプリ全体の背景。
    var background: Color { isNight ? Color(fcHex: 0x0D0202) : .black }
    /// カード・リスト行の面。
    var surface: Color { isNight ? Color(fcHex: 0x1F0705) : Color(fcHex: 0x131A24) }
    /// 面の中の区画（上限行など）。
    var surfaceRaised: Color { isNight ? Color(fcHex: 0x180504) : Color(fcHex: 0x11161F) }
    /// 選択中（現在の魚種）の行の地。
    var surfaceCurrent: Color { isNight ? Color(fcHex: 0x2A0A07) : Color(fcHex: 0x0E2417) }
    /// 境界線・選択中以外の枠。
    var border: Color { isNight ? Color(fcHex: 0x4A1712) : Color(fcHex: 0x2B3748) }
    /// 主テキスト。
    var textPrimary: Color { isNight ? Color(fcHex: 0xF0D9D5) : Color(fcHex: 0xE8EEF6) }
    /// 補助テキスト。
    var textSub: Color { isNight ? Color(fcHex: 0xC98A84) : Color(fcHex: 0x93A5BB) }
    /// 魚種名などの強調（薄い緑／夜間は赤）。
    var accent: Color { isNight ? Color(fcHex: 0xFF6B5E) : Color(fcHex: 0x7FD4A8) }
    /// カウント数字。
    var count: Color { isNight ? Color(fcHex: 0xFF6B5E) : .white }
    /// 主アクション（開始・確定）の地。
    /// 2026-12-12 の E案適用で、いわゆる「画面の緑」（Spotify 緑 #1DB954）を
    /// やめ、他の緑と揃えた素材寄りの緑に統一した（原則4）。
    var actionFill: Color { isNight ? Color(fcHex: 0x57150F) : Color(fcHex: 0x2FBF71) }
    /// 主アクションの文字。
    var actionText: Color { isNight ? Color(fcHex: 0xFFD9D5) : Color(fcHex: 0x04150A) }
    /// 明るい緑（進捗バー・トグル ON・選択枠）。
    var actionBright: Color { isNight ? Color(fcHex: 0xFF6B5E) : Color(fcHex: 0x2FBF71) }
    /// 注意（上限接近・節目表示）。
    var warn: Color { isNight ? Color(fcHex: 0xFF7A4E) : Color(fcHex: 0xFFB02E) }
    /// 危険（上限到達）。
    var danger: Color { isNight ? Color(fcHex: 0xFF6B5E) : Color(fcHex: 0xFF5A4E) }
    /// 下段のピルボタンの地。
    var pillFill: Color { isNight ? Color(fcHex: 0x260B09) : Color(fcHex: 0x232D3D) }
    /// 下段のピルボタンの文字。
    var pillText: Color { isNight ? Color(fcHex: 0xE8A49D) : Color(fcHex: 0xDBE6F2) }
    /// Undo ボタンの地（注意系の色味）。
    var undoFill: Color { isNight ? Color(fcHex: 0x33150E) : Color(fcHex: 0x3A2C14) }
    /// ステッパーの丸ボタンの地。
    var stepperFill: Color { isNight ? Color(fcHex: 0x33120E) : Color(fcHex: 0x2A3648) }
    /// 進捗バーの溝。
    var progressTrack: Color { isNight ? Color(fcHex: 0x260B09) : Color(fcHex: 0x1B2536) }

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
    /// 廃止し、画面全体を状態色の単色にした。状態表示（通常=深緑／
    /// 接近=琥珀／到達=赤）は色そのもので維持する。色の値は旧
    /// グラデーションの中心色を引き継いでいる。夜間は赤系のみ。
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
            return Color(fcHex: 0x123D21)
        }
    }
}

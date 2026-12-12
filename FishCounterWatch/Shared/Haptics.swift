#if os(watchOS)
import WatchKit

/// 振動フィードバック（要件定義の決定事項）。
///
/// 鳴らすのは次の3場面**だけ**。それ以外——画面遷移・釣行開始・終了確定・
/// 魚種切替・Undo——では鳴らさない（「画面遷移するたびの振動は入れない」
/// という確定フィードバックに基づく）。
///
/// - +1 登録時: 登録できたことの確認（見ないで押す操作の要）。
///   リリース（その場で放流した魚を「リリースとして +1」で数える操作）も
///   +1 系の登録として同じフィードバックにする（2026-12-12 仕様変更で
///   リリースは「鳴らさない」対象から外れた）
/// - 魚種ごとの10匹節目: 通常と違う強い振動に変える（S4）。
///   リリースの +1 で節目に達した場合も同じ
/// - キープ上限到達時: 最も強く（二度打ち）。W5 アラートと対にする
enum Haptics {
    /// +1 登録時。
    static func countRegistered() {
        WKInterfaceDevice.current().play(.success)
    }

    /// 魚種ごとの10匹節目到達時。
    static func milestone() {
        WKInterfaceDevice.current().play(.notification)
    }

    /// キープ上限到達時。
    static func limitReached() {
        WKInterfaceDevice.current().play(.notification)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            WKInterfaceDevice.current().play(.notification)
        }
    }
}
#endif

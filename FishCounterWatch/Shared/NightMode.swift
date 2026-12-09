import Foundation

/// 夜間モードの設定（自動／ON／OFF）。
///
/// 配信について（FishingCore README の申し送り）:
/// 本来、夜間モードを含むアプリ設定は iPhone 側で持ち、Watch へ配信する設計だが、
/// 設定配信の経路（AppSettings モデルの追加と applicationContext 配信）は
/// 後続フェーズで実装する。**当面は端末ローカルの設定**として UserDefaults に持ち、
/// Watch 単体でも切り替えられるようにしておく。配信が入ったら、
/// ここの読み出しを「配信された設定」へ差し替える。
enum NightModeSetting: String, CaseIterable, Identifiable {
    case auto
    case on
    case off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自動"
        case .on: return "ON"
        case .off: return "OFF"
        }
    }
}

enum NightMode {
    static let userDefaultsKey = "settings.nightMode"

    /// 現在のローカル設定。未設定なら自動。
    static var setting: NightModeSetting {
        get {
            UserDefaults.standard.string(forKey: userDefaultsKey)
                .flatMap(NightModeSetting.init(rawValue:)) ?? .auto
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: userDefaultsKey)
        }
    }

    /// いま夜間表示にすべきか。
    ///
    /// 自動の判定は日没連動が本筋だが、v1 のローカル実装では時刻ベース
    /// （18:00〜06:00 を夜とする）で近似する。太陽計算は後続フェーズ。
    static func isNight(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch setting {
        case .on:
            return true
        case .off:
            return false
        case .auto:
            let hour = calendar.component(.hour, from: date)
            return hour >= 18 || hour < 6
        }
    }
}

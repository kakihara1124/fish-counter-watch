import Foundation
import FishingCore

/// 夜間モードの設定（自動／ON／OFF）。
///
/// 配信について: iPhone の設定画面で変えた値は `AppSettings` として
/// Watch へ配信される（applicationContext。`AppSettingsSync` 参照）。
/// Watch 側の判定は「配信値があれば配信値、無ければ端末ローカル」の
/// 優先順位で解決する。iPhone 側は自分のローカル設定が正。
/// 端末ローカルの保持は UserDefaults（Watch 単体でも切り替え可能な
/// フォールバックとして残す）。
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

    /// 配信ペイロード側の値型（FishingCore）への変換。rawValue は揃えてある。
    var preference: NightModePreference {
        NightModePreference(rawValue: rawValue) ?? .auto
    }

    init(preference: NightModePreference) {
        self = NightModeSetting(rawValue: preference.rawValue) ?? .auto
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

    /// 実効設定。Watch では iPhone からの配信値を優先し、
    /// 配信が無ければ端末ローカルにフォールバックする。
    static var effectiveSetting: NightModeSetting {
        #if os(watchOS)
        if let delivered = DeliveredSettings.current {
            return NightModeSetting(preference: delivered.nightMode)
        }
        #endif
        return setting
    }

    /// いま夜間表示にすべきか。
    ///
    /// 自動の判定は日没連動が本筋だが、v1 では時刻ベース
    /// （18:00〜06:00 を夜とする）で近似する。太陽計算は後続フェーズ
    /// （フェーズAレビュー 中-3 として記録済み）。
    static func isNight(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch effectiveSetting {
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

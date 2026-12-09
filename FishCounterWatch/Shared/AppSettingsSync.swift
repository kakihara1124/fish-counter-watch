import Foundation
import FishingCore

/// アプリ設定の UserDefaults キー（iPhone / Watch 共通）。
///
/// iPhone 側の設定画面が書く値と、Watch 側が読む配信値のキーをここに集約する。
/// iOS 側の `PhoneSettingsKey` はこの定義へのエイリアスになっている。
enum AppSettingsKeys {
    /// サイズの表示・入力単位（SizeUnit の rawValue）。iPhone ローカルのみ。
    static let sizeUnit = "settings.sizeUnit"
    /// キープ上限アラートの既定 ON/OFF。
    static let keepLimitDefaultEnabled = "settings.keepLimitDefaultEnabled"
    /// キープ上限の既定値（匹）。
    static let keepLimitDefaultValue = "settings.keepLimitDefaultValue"
    /// 魚種リストの並び順（SpeciesSortMode の rawValue）。
    static let speciesSortMode = "settings.speciesSortMode"
    /// 夜間モード（NightModeSetting の rawValue）。`NightMode.userDefaultsKey` と同値。
    static let nightMode = "settings.nightMode"
    /// iPhone から配信された設定（AppSettings の JSON Data）。Watch 側が保持する。
    static let delivered = "settings.delivered"
}

/// iPhone から配信されたアプリ設定の受け皿（Watch 側）。
///
/// 配信は WatchConnectivity の applicationContext 経由で届き、
/// `AppModel` が受信してここへ保存する。Watch の各所（W1 の初期値、
/// 魚種リストの並び、夜間判定）は「配信があれば配信、無ければ端末ローカル」
/// の優先順位でこの値を読む（解決ロジックは FishingCore の
/// `TripStartDefaults` に集約し、テストで固定している）。
enum DeliveredSettings {

    /// 現在保持している配信設定。未受信なら nil。
    static var current: AppSettings? {
        UserDefaults.standard.data(forKey: AppSettingsKeys.delivered)
            .flatMap { AppSettings.decoded(from: $0) }
    }

    /// 受信した配信ペイロードを保存する。デコードできないデータは
    /// 「配信なし」と同じ扱いにし、既存の保持値も消す
    /// （壊れた値を握り続けてフォールバックが効かなくなるのを防ぐ）。
    static func store(_ data: Data) {
        if AppSettings.decoded(from: data) != nil {
            UserDefaults.standard.set(data, forKey: AppSettingsKeys.delivered)
        } else {
            UserDefaults.standard.removeObject(forKey: AppSettingsKeys.delivered)
        }
    }
}

#if os(iOS)
/// iPhone 側の現在値から配信ペイロードを組み立てる。
///
/// 設定画面（`SettingsView`）が UserDefaults に書いた値をそのまま読む。
/// `AppModel` が起動時と UserDefaults 変更時にこれを送り直すことで、
/// 設定画面の変更が追加の配線なしに Watch へ届く。
enum PhoneAppSettings {
    static func current() -> AppSettings {
        let defaults = UserDefaults.standard
        return AppSettings(
            keepLimitDefaultEnabled: defaults.bool(forKey: AppSettingsKeys.keepLimitDefaultEnabled),
            keepLimitDefaultValue: (defaults.object(forKey: AppSettingsKeys.keepLimitDefaultValue) as? Int) ?? 10,
            nightMode: NightMode.setting.preference,
            speciesSortMode: defaults.string(forKey: AppSettingsKeys.speciesSortMode)
                .flatMap(SpeciesSortMode.init(rawValue:)) ?? .frequency
        )
    }
}
#endif

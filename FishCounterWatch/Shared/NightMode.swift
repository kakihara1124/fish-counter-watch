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

    // MARK: - 最後に判明している座標（自動判定の日没連動用）

    /// 最後に判明している座標の保持キー。釣行開始時の GPS 座標
    /// （Watch の開始フロー／iPhone の同期済み Trip の開始座標）から
    /// 供給される。両アプリで同じキーを使う。
    static let lastKnownLatitudeKey = "location.lastKnownLatitude"
    static let lastKnownLongitudeKey = "location.lastKnownLongitude"

    /// 最後に判明している座標。未記録・不正値なら nil。
    /// (0, 0) は取得失敗時のダミーとして除外する（`CoordinateCapture` と同じ扱い）。
    static var lastKnownCoordinate: GeoCoordinate? {
        let defaults = UserDefaults.standard
        guard let latitude = defaults.object(forKey: lastKnownLatitudeKey) as? Double,
              let longitude = defaults.object(forKey: lastKnownLongitudeKey) as? Double,
              latitude >= -90, latitude <= 90,
              longitude >= -180, longitude <= 180,
              !(latitude == 0 && longitude == 0) else {
            return nil
        }
        return GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    /// 座標を「最後に判明している座標」として記録する。
    /// 書き込み側でも読み出し側と同等の範囲検証を行う（小-4 対応）:
    /// 範囲外・(0, 0) のダミーは記録しない（NaN は範囲比較で弾かれる）。
    static func recordLastKnownCoordinate(_ coordinate: GeoCoordinate) {
        guard coordinate.latitude >= -90, coordinate.latitude <= 90,
              coordinate.longitude >= -180, coordinate.longitude <= 180,
              !(coordinate.latitude == 0 && coordinate.longitude == 0) else {
            return
        }
        UserDefaults.standard.set(coordinate.latitude, forKey: lastKnownLatitudeKey)
        UserDefaults.standard.set(coordinate.longitude, forKey: lastKnownLongitudeKey)
    }

    /// Watch 側のその場上書き（2026-12-11 実機フィードバック項目1）。
    ///
    /// W1 の切替ボタンが書く Watch ローカルの値。"on" / "off" のどちらかが
    /// 入っていれば設定（iPhone 配信値・端末ローカル設定）より優先される。
    /// 未設定（nil）が「上書きなし」。iPhone 側の設定は既定のまま変えない。
    static let watchOverrideKey = "watch.nightModeOverride"

    /// Watch のその場上書き。nil は上書きなし。
    static var watchOverride: Bool? {
        get {
            switch UserDefaults.standard.string(forKey: watchOverrideKey) {
            case "on": return true
            case "off": return false
            default: return nil
            }
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue ? "on" : "off", forKey: watchOverrideKey)
            } else {
                UserDefaults.standard.removeObject(forKey: watchOverrideKey)
            }
        }
    }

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
    /// 自動の判定は日没連動（`SolarCalculator`、FishingCore の純関数）。
    /// 座標が判明していれば「日の入り以降〜日の出前」を夜とし、
    /// 座標が無い場合と、白夜・極夜で日の出／日の入りが定義できない場合は
    /// 従来の固定時刻（18:00〜06:00 を夜とする）にフォールバックする。
    static func isNight(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        #if os(watchOS)
        // Watch のその場上書きがあれば最優先（W1 の切替ボタン。項目1）。
        if let override = watchOverride {
            return override
        }
        #endif
        return isNightBySetting(at: date, calendar: calendar)
    }

    /// 設定（iPhone 配信値／端末ローカル設定）だけでの夜間判定。
    /// Watch のその場上書きは見ない（W1 切替ボタンの3状態サイクルが、
    /// 「設定の向き」と「上書きの向き」を比べるために使う）。
    static func isNightBySetting(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch effectiveSetting {
        case .on:
            return true
        case .off:
            return false
        case .auto:
            if let coordinate = lastKnownCoordinate,
               let night = SolarCalculator.isNight(
                   at: date,
                   latitude: coordinate.latitude,
                   longitude: coordinate.longitude,
                   timeZone: calendar.timeZone
               ) {
                return night
            }
            // フォールバック: 座標なし／白夜・極夜は固定時刻で判定する。
            let hour = calendar.component(.hour, from: date)
            return hour >= 18 || hour < 6
        }
    }
}

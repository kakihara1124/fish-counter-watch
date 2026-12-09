import Foundation
import FishingCore

/// iPhone 側の設定キー（UserDefaults）。
///
/// アプリ設定の iPhone → Watch 配信は後続フェーズ（FishingCore README 参照）のため、
/// 当面は端末ローカルの UserDefaults に持つ。キーは Shared の NightMode と
/// 同じ `settings.` 接頭辞で揃える。
enum PhoneSettingsKey {
    /// サイズの表示・入力単位（SizeUnit の rawValue）。
    static let sizeUnit = "settings.sizeUnit"
    /// キープ上限アラートの既定 ON/OFF（既定は OFF。要件 S1 の決定）。
    static let keepLimitDefaultEnabled = "settings.keepLimitDefaultEnabled"
    /// キープ上限の既定値（匹）。
    static let keepLimitDefaultValue = "settings.keepLimitDefaultValue"
    /// 魚種リストの並び順（SpeciesSortMode の rawValue）。
    static let speciesSortMode = "settings.speciesSortMode"
}

extension TripKind {
    /// iPhone 側の表示名。
    var phoneLabel: String {
        switch self {
        case .boat: return "船"
        case .shore: return "堤防・岸"
        case .pond: return "管理釣り場"
        }
    }
}

/// 日付・時刻の表示整形。
///
/// 日付の区切りは各レコードが保持するタイムゾーン基準で統一する（§2.8。
/// 端末の現在地 TZ で再解釈しない）。
enum TripDateText {

    private static func formatter(_ format: String, timeZoneID: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        formatter.dateFormat = format
        return formatter
    }

    /// "2026/12/7（日）"
    static func day(_ date: Date, timeZoneID: String) -> String {
        formatter("yyyy/M/d（E）", timeZoneID: timeZoneID).string(from: date)
    }

    /// "12/7（日）"
    static func monthDay(_ date: Date, timeZoneID: String) -> String {
        formatter("M/d（E）", timeZoneID: timeZoneID).string(from: date)
    }

    /// "6:32"
    static func time(_ date: Date, timeZoneID: String) -> String {
        formatter("H:mm", timeZoneID: timeZoneID).string(from: date)
    }

    /// 経過時間 "2:15"（時:分）。24時間以上は "26:05" のように時を積み上げる。
    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 3600, (seconds % 3600) / 60)
    }

    /// 所要時間 "5時間12分" ／ "32分"。
    static func duration(from start: Date, to end: Date) -> String {
        let minutes = max(0, Int(end.timeIntervalSince(start)) / 60)
        if minutes >= 60 {
            return "\(minutes / 60)時間\(minutes % 60)分"
        }
        return "\(minutes)分"
    }
}

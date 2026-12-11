import Foundation

/// 月齢の端末内計算（技術設計書 §4.5。外部データ不要・オフライン可）。
public enum MoonAgeCalculator {

    /// 朔望月（日）。
    public static let synodicMonthDays = 29.530588853

    /// 基準朔: 2000-01-06 18:14 UTC の新月。
    private static let referenceNewMoon = Date(timeIntervalSince1970: 947_182_440)

    /// 指定時刻の月齢（0以上・朔望月未満）。純関数。
    public static func moonAge(at date: Date) -> Double {
        let elapsedDays = date.timeIntervalSince(referenceNewMoon) / 86_400
        var age = elapsedDays.truncatingRemainder(dividingBy: synodicMonthDays)
        if age < 0 { age += synodicMonthDays }
        return age
    }

    /// 年月日・時刻（指定タイムゾーン）での月齢。
    public static func moonAge(
        year: Int, month: Int, day: Int, hour: Int = 12,
        timeZone: TimeZone = .asiaTokyo
    ) -> Double? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        guard let date = calendar.date(from: components) else { return nil }
        return moonAge(at: date)
    }

    /// 月齢からの潮まわり名の換算（§4.5 のフォールバック）。
    ///
    /// 潮汐データ側に種別がある場合はそちらを優先し、無い場合にのみ使う近似換算。
    /// 月齢を四捨五入した「月齢日」（0〜29）に対する一般的な対応表に基づく。
    public static func tideName(forMoonAge moonAge: Double) -> String {
        let d = Int((moonAge + 0.5).truncatingRemainder(dividingBy: 30))
        switch d {
        case 0, 1, 14, 15, 16, 29:
            return "大潮"
        case 5, 6, 7, 20, 21, 22:
            return "小潮"
        case 8, 23:
            return "長潮"
        case 9, 24:
            return "若潮"
        default:
            return "中潮"
        }
    }
}

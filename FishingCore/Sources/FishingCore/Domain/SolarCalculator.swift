import Foundation

/// ある地点・ある日の日の出／日の入り時刻（その地点のタイムゾーン基準）。
public struct SolarTimes: Equatable, Sendable {
    public var sunrise: Date
    public var sunset: Date

    public init(sunrise: Date, sunset: Date) {
        self.sunrise = sunrise
        self.sunset = sunset
    }
}

/// 日の出・日の入りの端末内計算（NOAA の近似アルゴリズム）。
///
/// 夜間モード「自動」の日没連動に使う。外部データ・ネットワークは使わず、
/// 緯度・経度・日付だけから計算する純関数群（MoonAgeCalculator と同じ流儀）。
/// 精度は実用上 ±2分程度（独立実装 astral 3.2 との照合で最大差 67 秒。
/// テストの期待値と許容差は SolarCalculatorTests 参照）。
///
/// 白夜・極夜など、その日に日の出／日の入りが定義できない場合は nil を返し、
/// 呼び出し側がフォールバックする（勝手に昼／夜へ寄せない）。
public enum SolarCalculator {

    /// 太陽の天頂角（度）。大気差と太陽の視半径を込みにした NOAA の慣用値
    /// （90° + 0.833°）。
    private static let sunriseZenithDegrees = 90.833

    /// 指定した日（`timeZone` での暦日）の日の出・日の入り。
    ///
    /// - 座標が不正（緯度 ±90 超・経度 ±180 超・NaN）なら nil
    /// - 白夜・極夜で日の出／日の入りが存在しない日は nil
    public static func sunTimes(
        on date: Date,
        latitude: Double,
        longitude: Double,
        timeZone: TimeZone
    ) -> SolarTimes? {
        guard latitude.isFinite, longitude.isFinite,
              latitude > -90, latitude < 90,
              longitude >= -180, longitude <= 180 else {
            return nil
        }

        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = timeZone
        let day = localCalendar.dateComponents([.year, .month, .day], from: date)
        guard let year = day.year, let month = day.month, let dayOfMonth = day.day else {
            return nil
        }

        // ユリウス日（その日の 12:00 UTC 基準で太陽位置を評価する）。
        let julianDay = julianDayAtNoonUTC(year: year, month: month, day: dayOfMonth)
        let t = (julianDay - 2_451_545.0) / 36_525.0

        // 太陽の平均経度・平均近点角（度）。
        let meanLongitude = (280.46646 + t * (36_000.76983 + 0.0003032 * t))
            .truncatingRemainder(dividingBy: 360)
        let meanAnomaly = 357.52911 + t * (35_999.05029 - 0.0001537 * t)
        // 軌道離心率。
        let eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        // 中心差。
        let meanAnomalyRad = degreesToRadians(meanAnomaly)
        let equationOfCenter = sin(meanAnomalyRad) * (1.914602 - t * (0.004817 + 0.000014 * t))
            + sin(2 * meanAnomalyRad) * (0.019993 - 0.000101 * t)
            + sin(3 * meanAnomalyRad) * 0.000289
        let trueLongitude = meanLongitude + equationOfCenter
        // 視黄経（大気差ではなく月・惑星摂動の補正込みの NOAA 式）。
        let omega = 125.04 - 1_934.136 * t
        let apparentLongitude = trueLongitude - 0.00569
            - 0.00478 * sin(degreesToRadians(omega))
        // 黄道傾斜角（補正込み）と太陽赤緯。
        let meanObliquity = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60
        let obliquity = meanObliquity + 0.00256 * cos(degreesToRadians(omega))
        let declination = radiansToDegrees(asin(
            sin(degreesToRadians(obliquity)) * sin(degreesToRadians(apparentLongitude))
        ))
        // 均時差（分）。
        let varY = pow(tan(degreesToRadians(obliquity) / 2), 2)
        let meanLongitudeRad = degreesToRadians(meanLongitude)
        let equationOfTimeMinutes = 4 * radiansToDegrees(
            varY * sin(2 * meanLongitudeRad)
                - 2 * eccentricity * sin(meanAnomalyRad)
                + 4 * eccentricity * varY * sin(meanAnomalyRad) * cos(2 * meanLongitudeRad)
                - 0.5 * varY * varY * sin(4 * meanLongitudeRad)
                - 1.25 * eccentricity * eccentricity * sin(2 * meanAnomalyRad)
        )

        // 日の出の時角。|cosH| > 1 は白夜（常に昼）または極夜（常に夜）で、
        // その日の日の出／日の入りは定義できない。
        let latitudeRad = degreesToRadians(latitude)
        let declinationRad = degreesToRadians(declination)
        let cosHourAngle = cos(degreesToRadians(sunriseZenithDegrees))
            / (cos(latitudeRad) * cos(declinationRad))
            - tan(latitudeRad) * tan(declinationRad)
        guard cosHourAngle >= -1, cosHourAngle <= 1 else { return nil }
        let hourAngle = radiansToDegrees(acos(cosHourAngle))

        // UTC の 0 時からの分数（NOAA の式。経度は東経を正とする）。
        let sunriseMinutesUTC = 720 - 4 * (longitude + hourAngle) - equationOfTimeMinutes
        let sunsetMinutesUTC = 720 - 4 * (longitude - hourAngle) - equationOfTimeMinutes

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let utcMidnight = utcCalendar.date(from: DateComponents(
            year: year, month: month, day: dayOfMonth
        )) else {
            return nil
        }
        return SolarTimes(
            sunrise: utcMidnight.addingTimeInterval(sunriseMinutesUTC * 60),
            sunset: utcMidnight.addingTimeInterval(sunsetMinutesUTC * 60)
        )
    }

    /// 指定時刻が夜（日の入り以降〜日の出前）かどうか。
    ///
    /// 日の出／日の入りが定義できない日（白夜・極夜）や座標不正は nil を返し、
    /// 呼び出し側のフォールバックに委ねる。
    public static func isNight(
        at date: Date,
        latitude: Double,
        longitude: Double,
        timeZone: TimeZone
    ) -> Bool? {
        guard let times = sunTimes(
            on: date, latitude: latitude, longitude: longitude, timeZone: timeZone
        ) else {
            return nil
        }
        return date < times.sunrise || date >= times.sunset
    }

    // MARK: - 内部

    /// グレゴリオ暦の年月日の 12:00 UTC におけるユリウス日。
    private static func julianDayAtNoonUTC(year: Int, month: Int, day: Int) -> Double {
        var y = year
        var m = month
        if m <= 2 {
            y -= 1
            m += 12
        }
        let a = y / 100
        let b = 2 - a + a / 4
        let dayStart = Double(Int(365.25 * Double(y + 4716)))
            + Double(Int(30.6001 * Double(m + 1)))
            + Double(day) + Double(b) - 1524.5
        return dayStart + 0.5
    }

    private static func degreesToRadians(_ degrees: Double) -> Double {
        degrees * .pi / 180
    }

    private static func radiansToDegrees(_ radians: Double) -> Double {
        radians * 180 / .pi
    }
}

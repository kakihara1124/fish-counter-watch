import Foundation

/// 気象庁 潮位表テキストデータの取得 URL を組み立てる純関数群。
///
/// 確認済み形式（2026-12-11 実地確認）:
/// `https://www.data.jma.go.jp/kaiyou/data/db/tide/suisan/txt/{年}/{地点記号}.txt`
/// 1ファイル = 1地点・1年分（365/366行、1行 = 1日）。
public enum JMATideURL {

    /// 地点・年のテキストデータ URL。地点記号が不正なら nil。
    public static func url(stationID: String, year: Int) -> URL? {
        guard stationID.count == 2,
              stationID.allSatisfy({ $0.isLetter || $0.isNumber }),
              (1900...2100).contains(year)
        else { return nil }
        return URL(
            string: "https://www.data.jma.go.jp/kaiyou/data/db/tide/suisan/txt/\(year)/\(stationID).txt"
        )
    }
}

/// パース失敗。黙って欠落データを作らず、行番号付きで正直に失敗する。
public enum JMATideParseError: Error, Equatable {
    /// 行の長さが固定長（136文字）と異なる。
    case invalidLineLength(line: Int, length: Int)
    /// 数値として読めないフィールドがある。
    case invalidField(line: Int, field: String)
    /// 日付として成立しない。
    case invalidDate(line: Int)
}

/// 気象庁 潮位表テキストデータ（suisan 系）のパーサ。
///
/// 形式仕様（気象庁「潮位表（PDF版・テキストデータ版）フォーマット」、
/// https://www.data.jma.go.jp/kaiyou/db/tide/suisan/readme.html 、2026-12-11 確認）:
/// 1行 = 136文字の固定長（改行 LF）。
/// - 1〜72文字目: 毎時潮位（3文字×24、0時〜23時、cm、右詰め、負値あり）
/// - 73〜78文字目: 年月日（年2桁・月2桁・日2桁、空白パディング）
/// - 79〜80文字目: 地点記号（2桁英数字）
/// - 81〜108文字目: 満潮×4（各7文字 = 時刻4桁〔時2桁+分2桁、空白パディング〕+ 潮位3桁cm）
/// - 109〜136文字目: 干潮×4（同形式）
/// - 満干潮が無いスロットは時刻 "9999"・潮位 "999"。
/// 潮位は潮位表基準面上の値（cm）。潮まわり名は含まれないため月齢換算で補う（§4.5）。
public enum JMATideParser {

    /// テキスト全体（1年分）をパースする。空行は読み飛ばす。
    /// 1行でも形式が壊れていれば throw する（部分的な成功で欠落を隠さない）。
    public static func parse(
        _ text: String,
        timeZone: TimeZone = .asiaTokyo
    ) throws -> [TideDay] {
        var days: [TideDay] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            days.append(try parseLine(line, lineNumber: index + 1, timeZone: timeZone))
        }
        return days
    }

    /// 1行（1日分）をパースする。
    public static func parseLine(
        _ line: String,
        lineNumber: Int = 1,
        timeZone: TimeZone = .asiaTokyo
    ) throws -> TideDay {
        let chars = Array(line)
        guard chars.count == 136 else {
            throw JMATideParseError.invalidLineLength(line: lineNumber, length: chars.count)
        }
        func field(_ range: Range<Int>) -> String {
            String(chars[range]).trimmingCharacters(in: .whitespaces)
        }
        func intField(_ range: Range<Int>, _ name: String) throws -> Int {
            guard let value = Int(field(range)) else {
                throw JMATideParseError.invalidField(line: lineNumber, field: name)
            }
            return value
        }

        // 毎時潮位: 3文字 × 24
        var hourly: [Int] = []
        for hour in 0..<24 {
            hourly.append(try intField((hour * 3)..<(hour * 3 + 3), "hourly[\(hour)]"))
        }

        // 年月日（年は2桁 → 2000年代として解釈する。この形式の公開データは2000年代のみ）
        let year = 2000 + (try intField(72..<74, "year"))
        let month = try intField(74..<76, "month")
        let day = try intField(76..<78, "day")
        let stationID = field(78..<80)
        guard !stationID.isEmpty else {
            throw JMATideParseError.invalidField(line: lineNumber, field: "station")
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var dayComponents = DateComponents()
        dayComponents.year = year
        dayComponents.month = month
        dayComponents.day = day
        // Calendar は範囲外の日付を繰り上げてしまうため、往復一致で実在日を確認する。
        guard (1...12).contains(month), (1...31).contains(day),
              let dayDate = calendar.date(from: dayComponents),
              calendar.component(.year, from: dayDate) == year,
              calendar.component(.month, from: dayDate) == month,
              calendar.component(.day, from: dayDate) == day
        else {
            throw JMATideParseError.invalidDate(line: lineNumber)
        }

        // 満潮スロット 81〜108文字目、干潮スロット 109〜136文字目（0始まりでは 80..<108 / 108..<136）
        func events(in range: Range<Int>, kind: TideEventKind) throws -> [TideEvent] {
            var result: [TideEvent] = []
            for slot in 0..<4 {
                let base = range.lowerBound + slot * 7
                let timeText = field(base..<(base + 4))
                if timeText == "9999" { continue }
                let hour = try intField(base..<(base + 2), "hour")
                let minute = try intField((base + 2)..<(base + 4), "minute")
                let level = try intField((base + 4)..<(base + 7), "level")
                var components = dayComponents
                components.hour = hour
                components.minute = minute
                guard let time = calendar.date(from: components),
                      (0...23).contains(hour), (0...59).contains(minute)
                else {
                    throw JMATideParseError.invalidField(line: lineNumber, field: "time")
                }
                result.append(TideEvent(kind: kind, time: time, levelCm: level))
            }
            return result
        }

        let events = try events(in: 80..<108, kind: .high) + events(in: 108..<136, kind: .low)
        let moonAge = MoonAgeCalculator.moonAge(
            year: year, month: month, day: day, hour: 12, timeZone: timeZone
        )
        return TideDay(
            stationID: stationID,
            year: year, month: month, day: day,
            events: events,
            hourlyLevelsCm: hourly,
            tideName: moonAge.map { MoonAgeCalculator.tideName(forMoonAge: $0) }
        )
    }
}

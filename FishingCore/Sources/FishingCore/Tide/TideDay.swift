import Foundation

/// 満潮／干潮の種別。
public enum TideEventKind: String, Codable, Sendable, Equatable {
    case high
    case low
}

/// 満潮・干潮の1イベント（実測＝予測表の点のみを保持し、補間値は保存しない。§4.4）。
public struct TideEvent: Codable, Sendable, Equatable {
    public var kind: TideEventKind
    /// 時刻（絶対時刻。パーサが地点のタイムゾーンで構築する）。
    public var time: Date
    /// 潮位（cm、潮位表基準面上の値。負値もあり得る）。
    public var levelCm: Int

    public init(kind: TideEventKind, time: Date, levelCm: Int) {
        self.kind = kind
        self.time = time
        self.levelCm = levelCm
    }
}

/// 1地点・1日分の潮汐ドメインモデル（技術設計書 §4.1）。
///
/// 取得元フォーマット（気象庁テキスト等）のパーサはこの型への変換だけを行い、
/// ドメイン側はフォーマットを知らない。取得元が変わってもこの型は変えない。
public struct TideDay: Codable, Sendable, Equatable {
    /// 気象庁の地点記号。
    public var stationID: String
    public var year: Int
    public var month: Int
    public var day: Int
    /// 満干潮イベント列（時刻順）。
    public var events: [TideEvent]
    /// 毎時潮位（0時〜23時、cm、潮位表基準面上の値）。潮位カーブ描画の実測点列。
    /// 取得元に毎時潮位が無い場合は空配列。
    public var hourlyLevelsCm: [Int]
    /// 潮まわり名（大潮／中潮／小潮／長潮／若潮）。
    /// 気象庁テキストデータには含まれないため、パーサが月齢換算（§4.5）で補う。
    public var tideName: String?

    public init(
        stationID: String,
        year: Int,
        month: Int,
        day: Int,
        events: [TideEvent],
        hourlyLevelsCm: [Int] = [],
        tideName: String? = nil
    ) {
        self.stationID = stationID
        self.year = year
        self.month = month
        self.day = day
        self.events = events.sorted { $0.time < $1.time }
        self.hourlyLevelsCm = hourlyLevelsCm
        self.tideName = tideName
    }

    /// 満潮イベント列（時刻順）。
    public var highTides: [TideEvent] { events.filter { $0.kind == .high } }
    /// 干潮イベント列（時刻順）。
    public var lowTides: [TideEvent] { events.filter { $0.kind == .low } }

    /// Trip に埋め込むスナップショットへの変換（§2.2 / §4.3）。
    ///
    /// `TideSnapshot` は満干潮を各2回分までしか持てないため、3回以上ある日は
    /// 時刻順の先頭2件を採用する（全イベントは TideDay／TideCache 側に残る）。
    /// - Parameter moonAge: 端末内計算の月齢。nil なら当日正午（地点TZ）で計算する。
    public func tideSnapshot(moonAge: Double? = nil, timeZone: TimeZone = .asiaTokyo) -> TideSnapshot {
        let highs = highTides
        let lows = lowTides
        let age = moonAge ?? MoonAgeCalculator.moonAge(
            year: year, month: month, day: day, hour: 12, timeZone: timeZone
        )
        return TideSnapshot(
            stationID: stationID,
            highTide1: highs.first?.time,
            lowTide1: lows.first?.time,
            highTide2: highs.count > 1 ? highs[1].time : nil,
            lowTide2: lows.count > 1 ? lows[1].time : nil,
            moonAge: age,
            tideName: tideName,
            highTide1LevelCm: highs.first?.levelCm,
            lowTide1LevelCm: lows.first?.levelCm,
            highTide2LevelCm: highs.count > 1 ? highs[1].levelCm : nil,
            lowTide2LevelCm: lows.count > 1 ? lows[1].levelCm : nil
        )
    }
}

extension TimeZone {
    /// 日本標準時。気象庁データの時刻解釈の既定値。
    public static var asiaTokyo: TimeZone {
        TimeZone(identifier: "Asia/Tokyo") ?? TimeZone(secondsFromGMT: 9 * 3600) ?? .current
    }
}

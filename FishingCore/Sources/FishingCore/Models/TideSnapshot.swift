import Foundation

/// 釣行当日の潮汐スナップショット（技術設計書 §2.2 のスナップショットフィールド群）。
///
/// 満干潮時刻は「後から遡れないデータ」のため、記録先行ルールにより Trip に埋め込んで保持する。
/// 潮位カーブの補間値などの近似値は保存しない（保存するのは満干潮の実測点のみ。§4.4）。
/// SwiftData では Codable な値型として Trip の属性に格納する。
public struct TideSnapshot: Codable, Sendable, Equatable {
    /// 使用した潮汐地点ID（気象庁の地点）。分析の再現性のため記録する。
    public var stationID: String?
    public var highTide1: Date?
    public var lowTide1: Date?
    public var highTide2: Date?
    public var lowTide2: Date?
    /// 月齢（端末内計算のスナップショット）。
    public var moonAge: Double?
    /// 潮まわり名（大潮／中潮／小潮／長潮／若潮）。潮汐データ側の種別を優先する（§4.5）。
    public var tideName: String?
    /// 各満干潮の潮位（cm、潮位表基準面上の値）。
    /// 後方互換のため Optional（旧データには存在せず nil になる）。
    public var highTide1LevelCm: Int?
    public var lowTide1LevelCm: Int?
    public var highTide2LevelCm: Int?
    public var lowTide2LevelCm: Int?

    public init(
        stationID: String? = nil,
        highTide1: Date? = nil,
        lowTide1: Date? = nil,
        highTide2: Date? = nil,
        lowTide2: Date? = nil,
        moonAge: Double? = nil,
        tideName: String? = nil,
        highTide1LevelCm: Int? = nil,
        lowTide1LevelCm: Int? = nil,
        highTide2LevelCm: Int? = nil,
        lowTide2LevelCm: Int? = nil
    ) {
        self.stationID = stationID
        self.highTide1 = highTide1
        self.lowTide1 = lowTide1
        self.highTide2 = highTide2
        self.lowTide2 = lowTide2
        self.moonAge = moonAge
        self.tideName = tideName
        self.highTide1LevelCm = highTide1LevelCm
        self.lowTide1LevelCm = lowTide1LevelCm
        self.highTide2LevelCm = highTide2LevelCm
        self.lowTide2LevelCm = lowTide2LevelCm
    }

    /// 満干潮の時刻が1つでも埋まっているか。
    /// 埋まるまでは転流点ヒット分布の対象外とする（§4.3）。
    public var hasTurningPoints: Bool {
        highTide1 != nil || lowTide1 != nil || highTide2 != nil || lowTide2 != nil
    }

    /// 満干潮の全時刻（時刻順）。転流点ヒット分布の計算に使う。
    public var turningPoints: [Date] {
        [highTide1, lowTide1, highTide2, lowTide2].compactMap { $0 }.sorted()
    }
}

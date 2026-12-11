import Foundation

/// 潮汐地点（気象庁の潮位表掲載地点）。
///
/// 地点マスタ本体は `TideStations.all`（アプリ同梱の静的データ。技術設計書 §4.2）。
/// `id` は気象庁の地点記号（2桁英数字）で、潮汐テキストデータのファイル名・
/// データ内の地点記号と同一。Trip にはこの ID を `tideStationID` として記録する。
public struct TideStation: Codable, Sendable, Equatable, Hashable {
    /// 気象庁の地点記号（例: 横浜 = "QS"、東京 = "TK"）。
    public var id: String
    /// 掲載地点名（例: "横浜"）。
    public var name: String
    /// 緯度（10進、北緯）。
    public var latitude: Double
    /// 経度（10進、東経）。
    public var longitude: Double

    public init(id: String, name: String, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    /// 任意の座標からの距離（m）。Haversine 式による純関数。
    public func distanceInMeters(latitude: Double, longitude: Double) -> Double {
        Self.distanceInMeters(
            fromLatitude: self.latitude, fromLongitude: self.longitude,
            toLatitude: latitude, toLongitude: longitude
        )
    }

    /// 2点間の距離（m、Haversine 式）。地球半径は平均値 6,371,000m。
    public static func distanceInMeters(
        fromLatitude: Double, fromLongitude: Double,
        toLatitude: Double, toLongitude: Double
    ) -> Double {
        let earthRadius = 6_371_000.0
        let dLat = (toLatitude - fromLatitude) * .pi / 180
        let dLon = (toLongitude - fromLongitude) * .pi / 180
        let lat1 = fromLatitude * .pi / 180
        let lat2 = toLatitude * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(a)))
    }
}

extension TideStations {

    /// GPS 座標に最も近い地点（技術設計書 §4.2 の自動選択）。
    /// 距離計算のみの純関数で、地点が1件も無い場合は nil。
    public static func nearest(
        latitude: Double,
        longitude: Double,
        among stations: [TideStation] = TideStations.all
    ) -> TideStation? {
        stations.min {
            $0.distanceInMeters(latitude: latitude, longitude: longitude)
                < $1.distanceInMeters(latitude: latitude, longitude: longitude)
        }
    }
}

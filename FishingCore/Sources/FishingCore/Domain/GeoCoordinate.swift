import Foundation

/// GPS 座標（値型）。Trip には latitude / longitude の2フィールドで保存するが、
/// 取得側の受け渡しと妥当性判定はこの型で扱う。
public struct GeoCoordinate: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// 取得した座標を Trip に記録してよいかの判定（純関数）。
///
/// 開始時の1回取得（要件 M7b）では、精度の悪い fix や取得失敗時の
/// ダミー値（0, 0）を「記録済み」にしてしまわないことが大事になる。
/// 判定を通らなかった fix は「座標なし」として扱い、後から遡れない
/// データを間違った値で埋めない。
public enum CoordinateCapture {

    /// 許容する水平精度の上限（m）。船・堤防の「場所」の代表点としては
    /// 100m あれば十分で、それより粗い fix は場所の同定に使えない。
    public static let maximumAcceptableAccuracy: Double = 100

    /// 座標と精度が記録に値するか。
    /// - 緯度は -90...90、経度は -180...180 の範囲内
    /// - (0, 0) は取得失敗時のダミーとして除外する（実在の海域でもあるが、
    ///   日本の利用者の釣行開始点にはなり得ない）
    /// - 精度は 0 以上（負値は無効な fix の印）かつ上限以下
    public static func isAcceptable(
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double
    ) -> Bool {
        guard latitude >= -90, latitude <= 90 else { return false }
        guard longitude >= -180, longitude <= 180 else { return false }
        guard !(latitude == 0 && longitude == 0) else { return false }
        guard horizontalAccuracy >= 0,
              horizontalAccuracy <= maximumAcceptableAccuracy else { return false }
        return true
    }

    /// `GeoCoordinate` 版。精度が妥当なら座標をそのまま返し、駄目なら nil。
    public static func validated(
        _ coordinate: GeoCoordinate,
        horizontalAccuracy: Double
    ) -> GeoCoordinate? {
        isAcceptable(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            horizontalAccuracy: horizontalAccuracy
        ) ? coordinate : nil
    }
}

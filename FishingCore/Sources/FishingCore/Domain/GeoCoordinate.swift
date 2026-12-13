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

/// 位置取得側が保持する「最新の fix」のスナップショット（値型）。
///
/// 釣行中は位置更新を回し続け、+1 の瞬間にこのスナップショットを
/// 同期的に読んでヒットへ付ける（+1 を GPS 待ちで遅くしないための設計。
/// 2026-12-14 ユーザー決定）。取得側（WatchLocationProvider）は
/// `CoordinateCapture` で妥当性を通った fix だけをここへ載せる前提だが、
/// 付与の可否は `HitCoordinateCapture` が改めて判定する（多層防御）。
public struct LocationFix: Equatable, Sendable {
    public var coordinate: GeoCoordinate
    /// 水平精度（m）。負値は無効な fix の印。
    public var horizontalAccuracy: Double
    /// fix が取得された時刻（CLLocation の timestamp）。
    public var capturedAt: Date

    public init(coordinate: GeoCoordinate, horizontalAccuracy: Double, capturedAt: Date) {
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.capturedAt = capturedAt
    }
}

/// +1 の瞬間に「最新の fix をヒットへ付けてよいか」の判定（純関数）。
///
/// 付ける条件は次の全て:
/// - fix が存在する
/// - fix の経過時間（`now - capturedAt`）が `maximumFixAge` 以内。
///   未来の fix（時計ずれ等で経過時間が負）は付けない
/// - 座標・精度が `CoordinateCapture` の妥当性（範囲・(0,0) 除外・
///   精度100m以下）を通る
///
/// 付けられない場合は「座標なしのヒット」として記録する（失敗にしない）。
/// しきい値は単体テスト（HitLocationTests）で境界ごと固定する。
public enum HitCoordinateCapture {

    /// ヒットへ付けられる fix の最大経過時間（秒）。
    ///
    /// 釣行中の継続更新は距離フィルタ10mで回るため、移動中は数十秒ごとに
    /// fix が更新される。漂流・停船中は更新が止まり得るが、2分以内の fix
    /// なら船の位置として実用上ずれは小さい（100m精度の枠内）。それより
    /// 古い fix は「そのヒットの場所」と言えなくなるため付けない。
    public static let maximumFixAge: TimeInterval = 120

    /// 判定時点 `now` でヒットへ付けるべき座標。付けられなければ nil。
    public static func coordinateToAttach(fix: LocationFix?, at now: Date) -> GeoCoordinate? {
        guard let fix else { return nil }
        let age = now.timeIntervalSince(fix.capturedAt)
        guard age >= 0, age <= maximumFixAge else { return nil }
        return CoordinateCapture.validated(
            fix.coordinate,
            horizontalAccuracy: fix.horizontalAccuracy
        )
    }
}

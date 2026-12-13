import CoreLocation
import FishingCore

/// Watch の位置取得（要件 M7b: 釣行開始時に1回だけ取得する）。
///
/// 方針:
/// - 開始操作は位置取得でブロックしない。開始は即座に行い、fix が取れたら
///   呼び出し側が `TripRepository.updateTripCoordinates` で後追い保存する
/// - 許可は初回の釣行開始時に、アプリ側の説明シート（W1）を出した後で
///   ここから OS の許可を求める。拒否・失敗の場合は座標なしで釣行を続ける
/// - 取得した fix は FishingCore の `CoordinateCapture` で妥当性を判定し、
///   精度の悪いもの・ダミー値は記録しない。粗い fix（精度100m超）では
///   終了せず、`startUpdatingLocation` で妥当な fix が得られるまで
///   タイムアウトまで待ち続ける（一発取得の `requestLocation` は
///   キャッシュ等の粗い fix で即終了してしまうため使わない）
///
/// スレッド: CLLocationManager の delegate はメインランループで呼ばれる前提で、
/// 本クラスの状態はメインからのみ触る（ViewModel と同じ実行コンテキスト）。
final class WatchLocationProvider: NSObject, CLLocationManagerDelegate {

    enum Authorization {
        case notDetermined
        case authorized
        case denied
    }

    private let manager = CLLocationManager()
    private var pendingCompletion: ((GeoCoordinate?) -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?

    /// fix の応答を待つ上限（秒）。これを超えたら座標なしとして釣行を続ける。
    private static let timeoutSeconds = 20

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        // 項目30: 既定（true）のままだと、静止していると CoreLocation が
        // 更新継続中に自動で止めてしまうことがある。釣行開始時はその場で
        // 静止しているのが普通であり、その経路で fix を取り逃さないよう
        // 自動停止を無効にする（取得は最大20秒で必ず止めるので電池影響は
        // 限定的）。なおアプリのサスペンド自体はこれでは防げないため、
        // サスペンドで窓が動かなかった場合の対策は呼び出し側の再試行
        // （WatchSessionModel.captureLocationIfNeeded）が担う。
        manager.pausesLocationUpdatesAutomatically = false
    }

    /// 取得リクエストが進行中かどうか（再試行の多重起動防止に使う）。
    var isCaptureInFlight: Bool { pendingCompletion != nil }

    var authorization: Authorization {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            return .authorized
        case .notDetermined:
            return .notDetermined
        default:
            return .denied
        }
    }

    /// OS の許可ダイアログを出す。呼び出し側は事前にアプリ内説明シートを
    /// 表示済みであること（プライバシーポリシー草案「初回の釣行開始前に
    /// 説明を表示し、許可を得た場合のみ」）。
    func requestAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    /// 1回だけ位置を取得する。
    ///
    /// - 許可済みなら即、位置更新（`startUpdatingLocation`）を開始する
    /// - 未決定なら自ら OS の許可を求め、結果を待ってから取得する
    ///   （説明シート直後の開始で、ダイアログの応答前に開始処理が進む
    ///   ため。ここで求めないと、説明シートで「許可しないで開始」を
    ///   選んだ後に二度と許可を求める機会がなく、毎回タイムアウトで
    ///   座標なしになっていた）
    /// - 拒否済み・失敗・タイムアウトなら nil で完了する
    ///
    /// completion は必ず1回だけ呼ばれる。終了時は必ず位置更新を止める。
    func requestSingleFix(completion: @escaping (GeoCoordinate?) -> Void) {
        finishPending(with: nil)
        switch authorization {
        case .denied:
            completion(nil)
        case .authorized:
            pendingCompletion = completion
            startTimeout()
            manager.startUpdatingLocation()
        case .notDetermined:
            pendingCompletion = completion
            startTimeout()
            manager.requestWhenInUseAuthorization()
            // 許可結果は locationManagerDidChangeAuthorization で受ける。
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard pendingCompletion != nil else { return }
        switch authorization {
        case .authorized:
            // タイムアウトは許可された時点から数え直す。未決定の間は
            // 許可ダイアログへの応答待ちで、ユーザーの応答が遅れても
            // 許可後に座標を取り切れるようにする（従来は requestSingleFix
            // 時点で起算していたため、応答に20秒超かかると許可後も
            // 即タイムアウトして座標が取れなかった）。
            startTimeout()
            manager.startUpdatingLocation()
        case .denied:
            finishPending(with: nil)
        case .notDetermined:
            break
        }
    }

    func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        // 妥当な fix が得られたら即終了する。粗い fix（精度100m超）や
        // 空の更新では終了せず、タイムアウトまで待ち続ける。
        guard let location = locations.last else { return }
        // キャッシュ fix の鮮度チェック: startUpdatingLocation の初回配信は
        // 過去に取得したキャッシュ位置のことがあり、精度が良くても古い fix
        // （例: 自宅で取得した前回位置）が開始地点に記録され得る。
        // 受信時点で60秒より前の fix は採用せず、新鮮な fix を待ち続ける。
        if Date().timeIntervalSince(location.timestamp) > 60 {
            return
        }
        let coordinate = GeoCoordinate(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        guard let validated = CoordinateCapture.validated(
            coordinate,
            horizontalAccuracy: location.horizontalAccuracy
        ) else {
            return
        }
        finishPending(with: validated)
    }

    func locationManager(
        _ manager: CLLocationManager,
        didFailWithError error: Error
    ) {
        // 一時的な取得不能（locationUnknown）は更新を続けて回復を待つ。
        // それ以外の失敗は座標なしで完了する。
        if let clError = error as? CLError, clError.code == .locationUnknown {
            return
        }
        finishPending(with: nil)
    }

    // MARK: - 内部

    private func startTimeout() {
        timeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.finishPending(with: nil)
        }
        timeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .seconds(Self.timeoutSeconds),
            execute: workItem
        )
    }

    private func finishPending(with coordinate: GeoCoordinate?) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        manager.stopUpdatingLocation()
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(coordinate)
    }
}

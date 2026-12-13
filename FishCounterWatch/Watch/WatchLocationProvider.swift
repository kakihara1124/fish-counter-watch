import CoreLocation
import FishingCore

/// Watch の位置取得（要件 M7b: 釣行開始時に1回取得する。加えて
/// 2026-12-14 からは釣行中だけ継続更新を回し、最新 fix を保持して
/// +1 の瞬間にヒットへ付ける「タップごとのGPS記録」も担う）。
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

    // MARK: - 釣行中の継続更新（タップごとのGPS記録。2026-12-14）

    /// 継続更新で得た最新の妥当な fix。+1 の瞬間に呼び出し側が同期的に
    /// 読み、`HitCoordinateCapture` の判定を通ればヒットへ付ける。
    /// +1 はこのスナップショットを読むだけで、GPS 取得を待たない。
    private(set) var latestFix: LocationFix?

    /// 継続更新を回し続ける意思（釣行中のみ true）。
    /// 開始時1回取得（`requestSingleFix`）と更新の開始／停止を共有するため、
    /// 1回取得の完了で更新を止めるのは継続更新が不要なときだけにする。
    private var wantsContinuousUpdates = false

    /// 継続更新の距離フィルタ（m）。電池配慮: 精度は開始時取得と同じ
    /// 100m級（kCLLocationAccuracyHundredMeters）のまま、10m 移動する
    /// までは新しい fix を配信しない。船の移動・漂流でも数十秒ごとに
    /// 更新される想定で、`HitCoordinateCapture.maximumFixAge`（120秒）と
    /// 釣り合う値にしてある。
    private static let continuousDistanceFilter: Double = 10

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        // 項目30の監査メモ: 静止時の自動停止を無効化する
        // `pausesLocationUpdatesAutomatically` は watchOS では利用不可
        // （CI のビルドで判明）。そのため「静止で更新が止まる」経路への
        // 対処はプロバイダ側では行えず、サスペンド等で取得窓が動かなかった
        // 場合の対策は呼び出し側の再試行
        // （WatchSessionModel.captureLocationIfNeeded）が担う。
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
            // 1回取得では距離フィルタを外し、最速で妥当な fix を取り切る
            // （継続更新のフィルタは取得完了時に戻す。finishPending 参照）。
            manager.distanceFilter = kCLDistanceFilterNone
            manager.startUpdatingLocation()
        case .notDetermined:
            pendingCompletion = completion
            startTimeout()
            manager.requestWhenInUseAuthorization()
            // 許可結果は locationManagerDidChangeAuthorization で受ける。
        }
    }

    /// 釣行中の継続更新を開始する（タップごとのGPS記録用）。
    ///
    /// 電池配慮: 回すのは釣行中だけ（開始〜終了）。精度は100m級、
    /// 距離フィルタ10m。許可が未決定の間は何もしない（許可を求めるのは
    /// 開始時の説明フローの役割で、ここでは求めない）。許可が後から
    /// 下りた場合は `locationManagerDidChangeAuthorization` から開始する。
    /// 拒否済みなら座標なしで釣行を続ける（従来どおり失敗にしない）。
    ///
    /// 繰り返し呼ぶこと自体は安全だが、無条件に冪等ではない:
    /// 開始時1回取得（`requestSingleFix`）が進行中の間は、その取得が
    /// 設定した距離フィルタ（`kCLDistanceFilterNone`）を上書きしない
    /// よう、継続更新の意思表示（フラグ設定）だけを行い、距離フィルタと
    /// 更新開始には触らない。フィルタの継続更新用（10m）への復帰は
    /// 1回取得の完了処理 `finishPending` が担う。1回取得が進行中で
    /// なければ、従来どおり即座に継続更新を開始する。
    func startContinuousUpdates() {
        // 新規開始（継続更新が不要→必要への遷移）のときだけ、前回釣行の
        // fix が残っていても次回釣行の +1 に混入しないようクリアする。
        // 既に継続更新中の再呼び出し（同期受信のたび等）では、現在の
        // 釣行の最新 fix を消さないようクリアしない。
        let isNewStart = !wantsContinuousUpdates
        wantsContinuousUpdates = true
        if isNewStart {
            latestFix = nil
        }
        guard authorization == .authorized else { return }
        // 1回取得が進行中なら距離フィルタに触らない（上記コメント参照）。
        guard pendingCompletion == nil else { return }
        manager.distanceFilter = Self.continuousDistanceFilter
        manager.startUpdatingLocation()
    }

    /// 継続更新を止める（釣行終了時）。開始時1回取得が進行中なら、
    /// その完了（finishPending）まで更新停止を遅らせる（その間に配信で
    /// 再セットされた latestFix は finishPending 側で消す）。
    func stopContinuousUpdates() {
        wantsContinuousUpdates = false
        latestFix = nil
        if pendingCompletion == nil {
            manager.stopUpdatingLocation()
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if pendingCompletion == nil {
            // 1回取得が進行中でなければ、釣行中の継続更新の開始だけを担う
            // （許可が開始後に下りたケース）。
            if authorization == .authorized, wantsContinuousUpdates {
                manager.distanceFilter = Self.continuousDistanceFilter
                manager.startUpdatingLocation()
            }
            return
        }
        switch authorization {
        case .authorized:
            // タイムアウトは許可された時点から数え直す。未決定の間は
            // 許可ダイアログへの応答待ちで、ユーザーの応答が遅れても
            // 許可後に座標を取り切れるようにする（従来は requestSingleFix
            // 時点で起算していたため、応答に20秒超かかると許可後も
            // 即タイムアウトして座標が取れなかった）。
            startTimeout()
            manager.distanceFilter = kCLDistanceFilterNone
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
        guard let location = locations.last else { return }
        // 継続更新の最新 fix として保持する（タップごとのGPS記録用）。
        // 妥当な fix だけを載せ、時刻が巻き戻る配信では上書きしない。
        // 鮮度（何秒まで付けるか）の判定は付け側の
        // `HitCoordinateCapture` が capturedAt を見て行うため、ここでは
        // 年齢で弾かない（開始時1回取得側の60秒ルールとは別系統）。
        //
        // 保持するのは「継続更新中」か「1回取得が進行中」の場合だけに
        // 限る。どちらでもない配信（例: 終了要求後に停止が遅れている間や
        // 停止直後の遅延配信）で latestFix を再セットすると、終了した
        // 釣行の座標が残り、次回釣行の +1 に混入し得るため。
        let rawCoordinate = GeoCoordinate(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        if wantsContinuousUpdates || pendingCompletion != nil,
           let validatedFix = CoordinateCapture.validated(
            rawCoordinate,
            horizontalAccuracy: location.horizontalAccuracy
        ) {
            if latestFix == nil || location.timestamp >= latestFix!.capturedAt {
                latestFix = LocationFix(
                    coordinate: validatedFix,
                    horizontalAccuracy: location.horizontalAccuracy,
                    capturedAt: location.timestamp
                )
            }
        }
        // 開始時1回取得が進行中でなければ、ここまででよい。
        guard pendingCompletion != nil else { return }
        // 妥当な fix が得られたら即終了する。粗い fix（精度100m超）や
        // 空の更新では終了せず、タイムアウトまで待ち続ける。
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
        // `finishPending` は1回取得の終了処理なので、進行中の1回取得が
        // ある場合だけ呼ぶ。継続更新だけが回っている状態では、許可剥奪
        // （denied）のときに保持中の fix を消す後始末だけを行う
        // （それ以外のエラーでは継続更新を止めず、回復を待つ）。
        guard pendingCompletion != nil else {
            if let clError = error as? CLError, clError.code == .denied {
                latestFix = nil
            }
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
        if wantsContinuousUpdates {
            // 釣行中は継続更新へ引き継ぐ: 更新は止めず、距離フィルタを
            // 継続更新用に戻す。latestFix は現在の釣行の fix として
            // 引き継ぐため消さない。
            manager.distanceFilter = Self.continuousDistanceFilter
        } else {
            // 継続更新へ引き継がない場合は、取得中に保持した fix を
            // ここで消す。終了要求（stopContinuousUpdates）が1回取得の
            // 完了まで遅れている間に配信で再セットされた fix が、
            // 釣行終了後も残って次回釣行の +1 に付くのを防ぐ。
            latestFix = nil
            manager.stopUpdatingLocation()
        }
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(coordinate)
    }
}

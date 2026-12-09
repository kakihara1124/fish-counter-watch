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
///   精度の悪いもの・ダミー値は記録しない
///
/// スレッド: CLLocationManager の delegate はメインランループで呼ばれる前提で、
/// 本クラスの状態はメインからのみ触る（ViewModel と同じ実行コンテキスト）。
final class WatchLocationProvider: NSObject, CLLocationManagerDelegate {

    /// 本クラスへの弱参照だけを持つ受け渡し用の箱（Swift 6 並行性対応）。
    ///
    /// タイムアウト用の Task から本クラスを直接捕捉すると「sending」な
    /// 受け渡しとして弾かれるため、`MainQueueSyncTransport` と同じ
    /// 弱参照ボックス経由にする。ボックスが受け渡すのは参照のみで、
    /// 状態へのアクセスは全てメイン側に寄せる前提で `@unchecked Sendable`。
    private final class WeakBox: @unchecked Sendable {
        weak var target: WatchLocationProvider?
    }

    enum Authorization {
        case notDetermined
        case authorized
        case denied
    }

    private let manager = CLLocationManager()
    private let timeoutBox = WeakBox()
    private var pendingCompletion: ((GeoCoordinate?) -> Void)?
    private var timeoutTask: Task<Void, Never>?

    /// fix の応答を待つ上限。これを超えたら座標なしとして釣行を続ける。
    private static let timeoutSeconds: UInt64 = 20

    override init() {
        super.init()
        timeoutBox.target = self
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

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
    /// - 許可済みなら即 `requestLocation`
    /// - 未決定なら許可の結果を待ってから取得する（説明シート直後の開始で、
    ///   ダイアログの応答前に開始処理が進むため）
    /// - 拒否済み・失敗・タイムアウトなら nil で完了する
    ///
    /// completion は必ず1回だけ呼ばれる。
    func requestSingleFix(completion: @escaping (GeoCoordinate?) -> Void) {
        finishPending(with: nil)
        switch authorization {
        case .denied:
            completion(nil)
        case .authorized:
            pendingCompletion = completion
            startTimeout()
            manager.requestLocation()
        case .notDetermined:
            pendingCompletion = completion
            startTimeout()
            // 許可結果は locationManagerDidChangeAuthorization で受ける。
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard pendingCompletion != nil else { return }
        switch authorization {
        case .authorized:
            manager.requestLocation()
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
        guard let location = locations.last else {
            finishPending(with: nil)
            return
        }
        let coordinate = GeoCoordinate(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        finishPending(with: CoordinateCapture.validated(
            coordinate,
            horizontalAccuracy: location.horizontalAccuracy
        ))
    }

    func locationManager(
        _ manager: CLLocationManager,
        didFailWithError error: Error
    ) {
        finishPending(with: nil)
    }

    // MARK: - 内部

    private func startTimeout() {
        timeoutTask?.cancel()
        let box = timeoutBox
        timeoutTask = Task {
            try? await Task.sleep(nanoseconds: Self.timeoutSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            // 状態はメイン側でのみ触る前提のため、メインへ寄せてから完了させる。
            await MainActor.run { box.target?.finishPending(with: nil) }
        }
    }

    private func finishPending(with coordinate: GeoCoordinate?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(coordinate)
    }
}

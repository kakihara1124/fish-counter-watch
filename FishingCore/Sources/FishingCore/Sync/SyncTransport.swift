import Foundation

/// 同期の伝送抽象（技術設計書 §3.2）。
///
/// 実体は `WatchConnectivityTransport`（WCSession）。
/// テストではインメモリのフェイク実装に差し替える。
///
/// 伝送の意味論:
/// - イベント送信は到達保証のある経路（transferUserInfo）を使う。
///   相手が圏外・電源 OFF でも OS がキューに保持し、接続回復時に届ける
/// - ack は「最新の状態で上書きされる」経路（updateApplicationContext）で返す。
///   ack は累積（適用済みの全印）なので、途中の ack が失われても
///   次の ack で回復できる
public protocol SyncTransport: AnyObject {
    /// イベントを受信したときに呼ばれる。
    var onReceiveEvent: ((SyncEvent) -> Void)? { get set }
    /// ack を受信したときに呼ばれる。
    var onReceiveAck: ((SyncAck) -> Void)? { get set }
    /// セッションが送信可能になったときに呼ばれる（レビュー 2-3 対応）。
    ///
    /// アクティベーション完了・到達可能性の回復が契機。`SyncCoordinator` は
    /// これを受けて未 ack イベントを自動で再送する。セッション未アクティブの
    /// 間に `send(event:)` で捨てられた送信は、この経路で回復する。
    var onActivated: (() -> Void)? { get set }
    /// ack の公開に失敗したときに呼ばれる（レビュー 2-2 対応）。
    ///
    /// 失敗した ack が渡る。`SyncCoordinator` はこれを受けて、印を絞った
    /// 縮小 ack で再送を試みる。失敗を握りつぶして「ある日を境に全 ack が
    /// 黙って止まる」事態を防ぐための通知。
    var onAckPublishFailed: ((SyncAck) -> Void)? { get set }

    /// 伝送を開始する（セッションのアクティベート）。
    func activate()
    /// イベントを1件送る（到達保証あり）。
    func send(event: SyncEvent)
    /// ack（累積）を公開する。
    func publishAck(_ ack: SyncAck)
}

/// アプリ設定（iPhone → Watch）の配信チャネル（フェーズA残作業・レビュー 中-1 対応）。
///
/// 設定は「最新の状態で上書きされる」applicationContext で送る（ack と同じ経路）。
/// ただし applicationContext は辞書全体の置き換えであるため、ack と設定は
/// **同じ辞書にキーを分けて併載**しないと、片方の公開がもう片方を消してしまう。
/// その併載の管理は `WatchConnectivityTransport` が担う（直近の ack と設定を
/// 保持し、どちらが更新されても両方入った辞書を送り直す）。
///
/// ペイロードは `AppSettings`（Domain）を JSON エンコードした `Data`。
/// 中身の解釈はアプリ側の責務で、本チャネルは不透明な Data として運ぶ。
public protocol AppSettingsChannel: AnyObject {
    /// 設定を受信したときに呼ばれる（Watch 側）。
    var onReceiveSettings: ((Data) -> Void)? { get set }
    /// 設定を公開する（iPhone 側）。次に相手が起動・復帰した時点で届く。
    func publishSettings(_ data: Data)
}

/// プラン判定結果（iPhone → Watch）の配信チャネル（技術設計書 §5.3）。
///
/// 経路はアプリ設定と同じ applicationContext（キーを分けて併載）。
/// ペイロードは `EntitlementState`（Domain）を JSON エンコードした `Data`。
/// Watch は StoreKit を一切叩かず、届いた判定結果で機能制限を適用する。
/// 中身の解釈はアプリ側の責務で、本チャネルは不透明な Data として運ぶ。
public protocol EntitlementChannel: AnyObject {
    /// 判定結果を受信したときに呼ばれる（Watch 側）。
    var onReceiveEntitlement: ((Data) -> Void)? { get set }
    /// 判定結果を公開する（iPhone 側）。次に相手が起動・復帰した時点で届く。
    func publishEntitlement(_ data: Data)
}

#if canImport(WatchConnectivity)
import WatchConnectivity

/// WatchConnectivity による伝送の最小実装。
///
/// - イベント: `transferUserInfo`（userInfo は plist 互換である必要があるため、
///   `SyncEvent` を JSON エンコードした `Data` を値として載せる。Data は plist 互換）
/// - ack: `updateApplicationContext`（同様に JSON の Data を載せる）
///
/// 注意（最小実装の割り切り）:
/// - WCSession の delegate コールバックはバックグラウンドキューで呼ばれる。
///   受け手（`SyncCoordinator` → SwiftData）は専用の実行コンテキストへ
///   ディスパッチする前提とし、本クラスではスレッドの面倒は見ない
/// - 到達可能性（reachable）を使うリアルタイム経路（sendMessage）は v1 では使わない。
///   釣行中の iPhone ミラー表示は transferUserInfo の到着で更新されれば十分とし、
///   正データの経路と一本化する（§3.2 の「正は transferUserInfo 側」の原則）
public final class WatchConnectivityTransport: NSObject, SyncTransport, AppSettingsChannel, EntitlementChannel, WCSessionDelegate {

    private enum Keys {
        static let event = "syncEvent"
        static let ack = "syncAck"
        static let settings = "appSettings"
        static let entitlement = "entitlementState"
    }

    public var onReceiveEvent: ((SyncEvent) -> Void)?
    public var onReceiveAck: ((SyncAck) -> Void)?
    public var onActivated: (() -> Void)?
    public var onAckPublishFailed: ((SyncAck) -> Void)?
    public var onReceiveSettings: ((Data) -> Void)?
    public var onReceiveEntitlement: ((Data) -> Void)?

    /// applicationContext に併載する直近の ack（JSON Data）。
    /// ack と設定は同じ辞書を共有するため、片方だけ送り直すと他方が消える。
    /// 両方を保持し、更新のたびに揃えて送る。
    private var lastAckData: Data?
    /// applicationContext に併載する直近のアプリ設定（JSON Data）。iPhone 側のみが持つ。
    private var lastSettingsData: Data?
    /// applicationContext に併載する直近のプラン判定結果（JSON Data）。iPhone 側のみが持つ。
    private var lastEntitlementData: Data?

    private let session: WCSession?

    public override init() {
        self.session = WCSession.isSupported() ? WCSession.default : nil
        super.init()
        session?.delegate = self
    }

    public func activate() {
        session?.activate()
    }

    public func send(event: SyncEvent) {
        guard let session, session.activationState == .activated else { return }
        guard let data = try? JSONEncoder().encode(event) else { return }
        _ = session.transferUserInfo([Keys.event: data])
    }

    public func publishAck(_ ack: SyncAck) {
        guard let session, session.activationState == .activated,
              let data = try? JSONEncoder().encode(ack) else {
            // 失敗を握りつぶさず通知する（レビュー 2-2）。
            // Coordinator 側が縮小 ack で再送を試みる。
            onAckPublishFailed?(ack)
            return
        }
        lastAckData = data
        if !publishApplicationContext() {
            // context の更新自体に失敗した場合も、握りつぶさず通知する（レビュー 2-2）。
            onAckPublishFailed?(ack)
        }
    }

    public func publishSettings(_ data: Data) {
        lastSettingsData = data
        publishApplicationContext()
    }

    public func publishEntitlement(_ data: Data) {
        lastEntitlementData = data
        publishApplicationContext()
    }

    /// 直近の ack・設定・プラン判定結果を揃えた辞書で applicationContext を更新する。
    /// 戻り値は更新できたかどうか（セッション未アクティブ・例外時は false）。
    ///
    /// セッション未アクティブの間は送れないが、保持した値は残るため、
    /// アクティベーション完了時（`onActivated` のタイミング）に Coordinator の
    /// 再送フローと合わせて次回の publish で回復する。設定については
    /// アプリ側が起動時にも再送するため、ここで黙って保持するだけでよい。
    @discardableResult
    private func publishApplicationContext() -> Bool {
        guard let session, session.activationState == .activated else { return false }
        var context: [String: Any] = [:]
        if let lastAckData {
            context[Keys.ack] = lastAckData
        }
        if let lastSettingsData {
            context[Keys.settings] = lastSettingsData
        }
        if let lastEntitlementData {
            context[Keys.entitlement] = lastEntitlementData
        }
        guard !context.isEmpty else { return false }
        do {
            try session.updateApplicationContext(context)
            return true
        } catch {
            return false
        }
    }

    // MARK: - WCSessionDelegate

    public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        // アクティベーションが完了したら送信可能になったことを通知する
        // （レビュー 2-3）。Coordinator は未 ack イベントを自動再送する。
        // コールドスタート直後の釣行開始で、未アクティブの間に捨てられた
        // 送信はこの経路で回復する。
        if activationState == .activated, error == nil {
            // 未アクティブの間に保持していた ack／設定があれば、この時点で送り直す。
            publishApplicationContext()
            onActivated?()
        }
    }

    #if os(iOS)
    public func sessionReachabilityDidChange(_ session: WCSession) {
        // 到達可能性の回復も同じ再送経路に寄せる（レビュー 2-3）。
        if session.isReachable {
            onActivated?()
        }
    }
    #endif

    public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo[Keys.event] as? Data,
              let event = try? JSONDecoder().decode(SyncEvent.self, from: data) else { return }
        onReceiveEvent?(event)
    }

    public func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        // ack と設定は同じ辞書に併載されて届く。キーの有無でそれぞれ処理する
        // （片方だけの辞書もあり得るため、早期 return で束ねない）。
        if let data = applicationContext[Keys.ack] as? Data,
           let ack = try? JSONDecoder().decode(SyncAck.self, from: data) {
            onReceiveAck?(ack)
        }
        if let data = applicationContext[Keys.settings] as? Data {
            onReceiveSettings?(data)
        }
        if let data = applicationContext[Keys.entitlement] as? Data {
            onReceiveEntitlement?(data)
        }
    }

    #if os(iOS)
    public func sessionDidBecomeInactive(_ session: WCSession) {}

    public func sessionDidDeactivate(_ session: WCSession) {
        // 新しい Watch とのペアリング切替に備え、再度アクティベートする（Apple の推奨パターン）。
        session.activate()
    }
    #endif
}
#endif

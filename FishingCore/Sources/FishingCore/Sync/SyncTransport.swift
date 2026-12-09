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
public final class WatchConnectivityTransport: NSObject, SyncTransport, WCSessionDelegate {

    private enum Keys {
        static let event = "syncEvent"
        static let ack = "syncAck"
    }

    public var onReceiveEvent: ((SyncEvent) -> Void)?
    public var onReceiveAck: ((SyncAck) -> Void)?
    public var onActivated: (() -> Void)?
    public var onAckPublishFailed: ((SyncAck) -> Void)?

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
        do {
            try session.updateApplicationContext([Keys.ack: data])
        } catch {
            onAckPublishFailed?(ack)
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
        guard let data = applicationContext[Keys.ack] as? Data,
              let ack = try? JSONDecoder().decode(SyncAck.self, from: data) else { return }
        onReceiveAck?(ack)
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

import Foundation
import FishingCore

/// WCSession のコールバックをメインキューへ寄せるアプリ側アダプタ。
///
/// 背景: `WatchConnectivityTransport` の delegate コールバックはバックグラウンド
/// キューで呼ばれる一方、`SyncCoordinator` と SwiftData（`ModelContext`）は
/// リポジトリと同じ実行コンテキスト（＝メイン）で動かす前提になっている
/// （FishingCore README「次に作るもの」1 の申し送り）。
/// そこで受信系のコールバックを全てメインキューへディスパッチしてから
/// Coordinator に渡す。送信系（activate / send / publishAck）はそのまま委譲する。
///
/// 実装上の注意（Swift 6 の並行性チェックへの対応）:
/// 本クラスのインスタンス自体を WCSession 側のクロージャで捕捉すると、
/// 可変状態を持つ非 Sendable クラスの受け渡しとして弾かれる。そのため
/// クロージャからは弱参照ボックスだけを捕捉し、メインキュー側でボックス
/// 経由で本クラスへ辿る。ボックスが受け渡すのは参照のみで、ハンドラの
/// 設定（配線時・メイン）と読み取り（メインキュー上）が競合しない前提で
/// `@unchecked Sendable` とする。
final class MainQueueSyncTransport: SyncTransport, AppSettingsChannel, EntitlementChannel {

    /// 本クラスへの弱参照だけを持つ受け渡し用の箱。
    private final class WeakBox: @unchecked Sendable {
        weak var target: MainQueueSyncTransport?
    }

    private let inner: WatchConnectivityTransport
    private let box = WeakBox()

    var onReceiveEvent: ((SyncEvent) -> Void)?
    var onReceiveAck: ((SyncAck) -> Void)?
    var onActivated: (() -> Void)?
    var onAckPublishFailed: ((SyncAck) -> Void)?
    var onReceiveSettings: ((Data) -> Void)?
    var onReceiveEntitlement: ((Data) -> Void)?

    init(inner: WatchConnectivityTransport) {
        self.inner = inner
        box.target = self
        let box = self.box
        inner.onReceiveEvent = { event in
            DispatchQueue.main.async { box.target?.onReceiveEvent?(event) }
        }
        inner.onReceiveAck = { ack in
            DispatchQueue.main.async { box.target?.onReceiveAck?(ack) }
        }
        inner.onActivated = {
            DispatchQueue.main.async { box.target?.onActivated?() }
        }
        inner.onAckPublishFailed = { ack in
            DispatchQueue.main.async { box.target?.onAckPublishFailed?(ack) }
        }
        inner.onReceiveSettings = { data in
            DispatchQueue.main.async { box.target?.onReceiveSettings?(data) }
        }
        inner.onReceiveEntitlement = { data in
            DispatchQueue.main.async { box.target?.onReceiveEntitlement?(data) }
        }
    }

    func activate() {
        inner.activate()
    }

    func send(event: SyncEvent) {
        inner.send(event: event)
    }

    func publishAck(_ ack: SyncAck) {
        inner.publishAck(ack)
    }

    func publishSettings(_ data: Data) {
        inner.publishSettings(data)
    }

    func publishEntitlement(_ data: Data) {
        inner.publishEntitlement(data)
    }
}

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
final class MainQueueSyncTransport: SyncTransport {
    private let inner: WatchConnectivityTransport

    var onReceiveEvent: ((SyncEvent) -> Void)?
    var onReceiveAck: ((SyncAck) -> Void)?
    var onActivated: (() -> Void)?
    var onAckPublishFailed: ((SyncAck) -> Void)?

    init(inner: WatchConnectivityTransport) {
        self.inner = inner
        inner.onReceiveEvent = { [weak self] event in
            DispatchQueue.main.async { self?.onReceiveEvent?(event) }
        }
        inner.onReceiveAck = { [weak self] ack in
            DispatchQueue.main.async { self?.onReceiveAck?(ack) }
        }
        inner.onActivated = { [weak self] in
            DispatchQueue.main.async { self?.onActivated?() }
        }
        inner.onAckPublishFailed = { [weak self] ack in
            DispatchQueue.main.async { self?.onAckPublishFailed?(ack) }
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
}

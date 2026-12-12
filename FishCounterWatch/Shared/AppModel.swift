import Foundation
import SwiftData
import FishingCore

/// アプリの土台。iPhone / Watch 両アプリ共通で、App 構造体（ルート）が生成し、
/// アプリの生存期間中ずっと保持する。
///
/// 責務:
/// - `ModelContainer` の生成（FishingCore のファクトリ経由で両アプリの定義を揃える）
/// - `TripRepository` の生成
/// - `SyncCoordinator` の生成・起動・**保持**
/// - 魚種プリセット改定（18種 → 3種）に伴う移行措置（旧プリセットの整理と新3種の保証）
///
/// ## 所有構造（レビュー N-1 への対応）
///
/// `SyncCoordinator` は、リポジトリの `onRecordChange` と transport の
/// コールバックから `[weak self]` で参照される。つまり **Coordinator を
/// 保持し続けるのはアプリ側の責務**であり、保持を外すとクラッシュもログもなく
/// 同期だけが静かに止まる（FishingCore のテストで実際に踏んだ事故。f255992）。
///
/// そのため所有者はここ（AppModel）に一本化する:
///
/// - App 構造体が `@State` で AppModel を保持する（＝アプリ終了まで生存する）
/// - AppModel が container / repository / syncCoordinator を強参照で保持する
/// - 画面（View / ViewModel）は AppModel を environment 経由で借りるだけで、
///   Coordinator を自前で生成・保持しない
///
/// スレッドについて: 本クラスと所有物はメインキューから使うこと。
/// 同期の受信系コールバックは `MainQueueSyncTransport` がメインキューへ
/// 寄せてから Coordinator に届けるため、この前提は構造で担保される。
@Observable
final class AppModel {
    /// SwiftData のコンテナ。両アプリともこの1つを共有する。
    let container: ModelContainer
    /// データの読み書き口。画面はこのリポジトリ経由でのみデータを触る。
    let repository: TripRepository
    /// 同期コーディネータ。**本クラスが強参照で保持する**（上記 N-1 の所有パターン）。
    let syncCoordinator: SyncCoordinator
    /// 設定配信チャネル（applicationContext）。iPhone はここから設定を送り、
    /// Watch はここで受け取る。transport 本体は Coordinator と共有する1本。
    private let settingsChannel: MainQueueSyncTransport
    /// iPhone 側: 設定の変更を検知して再送するための監視トークン。
    private var defaultsObserver: NSObjectProtocol?
    /// 永続ストアを開けずインメモリにフォールバックした場合のエラー内容（診断用）。
    private(set) var startupError: String?

    init() {
        let container: ModelContainer
        var startupError: String?
        do {
            container = try ModelContainer.fishingCore()
        } catch {
            // ストアを開けない場合でも起動だけは通す（記録先がない状態で
            // 落ち続けるより、セッション内だけでも使える方がましなため）。
            startupError = String(describing: error)
            container = try! ModelContainer.fishingCore(isStoredInMemoryOnly: true)
        }
        self.container = container
        self.startupError = startupError

        let repository = TripRepository(container: container)
        self.repository = repository

        let transport = MainQueueSyncTransport(inner: WatchConnectivityTransport())
        self.settingsChannel = transport
        let coordinator = SyncCoordinator(
            repository: repository,
            transport: transport,
            deviceID: Self.syncDeviceID()
        )
        self.syncCoordinator = coordinator
        coordinator.start()

        setupSettingsDelivery()

        revisePresetSpeciesIfNeeded()
        seedFieldPresetsIfNeeded()

        #if DEBUG
        // UI テスト専用のシード（起動引数があるときだけ動く。本番には含まれない）。
        UITestSeed.applyIfNeeded(repository: repository)
        #endif
    }

    /// アプリ設定の iPhone → Watch 配信の配線（フェーズA残作業・レビュー 中-1）。
    ///
    /// - Watch: 受信したペイロードを `DeliveredSettings` に保存するだけ。
    ///   W1 の初期値・並び順・夜間判定は表示のたびにそこを読む
    /// - iPhone: 現在の設定を組み立てて送る。設定画面は UserDefaults に
    ///   書くだけなので、変更の検知は UserDefaults の変更通知に寄せ、
    ///   対象キーを含む変更で送り直す（再送は冪等で安価）
    private func setupSettingsDelivery() {
        #if os(watchOS)
        settingsChannel.onReceiveSettings = { data in
            DeliveredSettings.store(data)
        }
        settingsChannel.onReceiveEntitlement = { data in
            DeliveredEntitlement.store(data)
        }
        #elseif os(iOS)
        publishAppSettings()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            self?.publishAppSettings()
        }
        #endif
    }

    #if os(iOS)
    /// 現在の設定を Watch へ送り直す（iPhone 側のみ）。
    private func publishAppSettings() {
        if let data = PhoneAppSettings.current().encodedData() {
            settingsChannel.publishSettings(data)
        }
    }

    /// プラン判定結果を Watch へ送る（iPhone 側のみ）。
    ///
    /// 判定そのものは `SubscriptionManager`（iOS）の責務で、ここは
    /// 伝送の中継だけを行う。購入・復元のたびに最新結果が送り直される。
    func publishEntitlement(_ data: Data) {
        settingsChannel.publishEntitlement(data)
    }
    #endif

    /// 同期イベントに載せる端末識別子。端末ごとに1つ発番して使い回す。
    private static func syncDeviceID() -> String {
        let key = "sync.deviceID"
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: key)
        return newID
    }

    /// 魚種プリセット改定（18種 → 3種）に伴う移行措置
    /// （2026-12-12 実機フィードバック項目7の明確化）。
    ///
    /// 経緯: 当初は初回起動時に地域プリセット（日本18種）を iPhone 側でのみ
    /// 投入していた。2026-12-11 の実機フィードバック「初期プリセット
    /// いらない」を受け、前ラウンドでは未使用プリセットの整理（v1移行）を
    /// 行ったが、ユーザーの真意は「プリセットは3種類（アジ・マダイ・
    /// アオリイカ）でいい」だったため、本ラウンドで改定する。
    ///
    /// 移行として一度だけ `reviseJapanPresets()` を実行する:
    /// - 旧18種プリセット由来で新3種に含まれない魚種は、ヒット実績が
    ///   あっても論理削除する（ユーザーの明示指示。履歴表示の名前は残る）
    /// - 新3種は候補に揃える（v1移行で消えたアジは復活させる）
    /// - ユーザーが自分で追加した魚種には触れない
    ///
    /// 新規インストールではこの移行がそのまま初期投入になる（空のストア
    /// では新3種の投入だけが行われる）。削除・投入は同期で Watch にも
    /// 伝播する。実行は iPhone 側に寄せる（両端で別々に走らせないため）。
    /// 前ラウンドの v1 フラグとは独立した新しいフラグで管理するため、
    /// v1 実行済みの実機でも本移行が一度だけ正しく走る。
    private func revisePresetSpeciesIfNeeded() {
        #if os(iOS)
        let key = "migration.presetRevision.v2"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        // フラグは移行が成功したときだけ立てる（独立レビュー 中 指摘:
        // 失敗時に立てると二度と再実行されずプリセットが残り続ける）。
        do {
            _ = try repository.reviseJapanPresets()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            // 次回起動時に再試行する。
        }
        #endif
    }

    /// フィールドプリセット（堤防・船・磯・管理釣り場）の初回投入
    /// （2026-12-12 実機フィードバック第3ラウンド）。
    ///
    /// `revisePresetSpeciesIfNeeded()` と同じ作り: iPhone 側でのみ一度だけ
    /// `seedFieldPresets()` を実行し、フラグは成功したときだけ立てる。
    /// seed 側は同名フィールドがあれば再投入しないため、ユーザーが
    /// 自分で同名を追加済みでも二重にならず、削除済みプリセットも
    /// 復活しない。
    private func seedFieldPresetsIfNeeded() {
        #if os(iOS)
        let key = "migration.fieldPresets.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            _ = try repository.seedFieldPresets()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            // 次回起動時に再試行する。
        }
        #endif
    }
}

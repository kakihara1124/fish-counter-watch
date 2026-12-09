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
/// - 初回起動時の魚種プリセット投入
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
        let coordinator = SyncCoordinator(
            repository: repository,
            transport: transport,
            deviceID: Self.syncDeviceID()
        )
        self.syncCoordinator = coordinator
        coordinator.start()

        seedSpeciesIfNeeded()
    }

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

    /// 初回起動時に地域プリセット（日本18種）を投入する。**iPhone 側でのみ行う**。
    ///
    /// 候補が空のときだけ投入し、投入自体の重複防止はリポジトリ側の
    /// 同名チェックに委ねる。
    ///
    /// iPhone 側に寄せた理由（フェーズA-2）: Watch / iPhone の両方が未投入のまま
    /// 同期前にそれぞれ投入すると、同期マージが ID 単位のため同名・別 ID の
    /// 魚種が重複しうる。投入を iPhone だけにすれば、Watch へは同期で
    /// 同じ ID の魚種が届くため重複しない（名寄せは当面不要になる）。
    /// Watch 単体で先に起動した場合は候補が空のままになるが、iPhone と
    /// 近づいた時点で同期されて候補が揃う。
    private func seedSpeciesIfNeeded() {
        #if os(iOS)
        guard let candidates = try? repository.speciesCandidates(), candidates.isEmpty else {
            return
        }
        _ = try? repository.seedSpeciesPresets(
            SpeciesPresets.japan,
            regionPresetID: SpeciesPresets.japanRegionID
        )
        #endif
    }
}

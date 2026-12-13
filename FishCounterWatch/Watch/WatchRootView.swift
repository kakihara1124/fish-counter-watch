import SwiftUI

/// Watch アプリのルート。画面の出し分け（状態機械）だけを担い、
/// 実データと操作は `WatchSessionModel` に委ねる。
struct WatchRootView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: WatchSessionModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session {
                content(session)
            } else {
                ProgressView()
            }
        }
        // watchOS は常時ダークだが、iPhone 側と揃えて明示しておく
        // （システム描画の文字色が背景に同化する事故の再発防止）。
        .preferredColorScheme(.dark)
        .task {
            if session == nil {
                let model = WatchSessionModel(appModel: appModel)
                model.bootstrap()
                session = model
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 復帰時に夜間判定（自動モード）と配信設定を再評価する。
            // あわせてセッション再読込＋スナップショット再書を行う
            // （重大-1 対応: バックグラウンド中に届いた同期受信の
            // 取りこぼし防止。フォアグラウンド中の受信はコーディネータの
            // 適用完了通知が担う）。
            if phase == .active {
                session?.refreshDeliveredSettings()
                session?.handleRemoteChangeApplied()
                // 座標未取得の進行中釣行は、画面復帰のたびに再取得を
                // 試みる（項目30: 開始直後の1回だけでは、手首を下ろして
                // サスペンドされると取り逃すため）。
                session?.captureLocationIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func content(_ session: WatchSessionModel) -> some View {
        switch session.screen {
        case .start:
            W1StartView(session: session)
        case .startSpecies:
            SpeciesListView(session: session, mode: .startSelection)
        case .createSpecies:
            SpeciesCreateView(session: session)
        case .startField:
            FieldListView(session: session)
        case .counter:
            W2CounterView(session: session)
        case .switchSpecies:
            SpeciesListView(session: session, mode: .switching)
        case .finish:
            W4FinishView(session: session)
        case .finishSummary:
            W4SummaryView(session: session)
        }
    }
}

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
        .task {
            if session == nil {
                let model = WatchSessionModel(appModel: appModel)
                model.bootstrap()
                session = model
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 復帰時に夜間判定（自動モード）と配信設定を再評価する。
            if phase == .active {
                session?.refreshDeliveredSettings()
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
        case .counter:
            W2CounterView(session: session)
        case .switchSpecies:
            SpeciesListView(session: session, mode: .switching)
        case .finish:
            W4FinishView(session: session)
        }
    }
}

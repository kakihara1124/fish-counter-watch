import SwiftUI

/// iPhone 側のルート画面（4タブ：ホーム／履歴／分析／設定）。
///
/// 土台（`AppModel`）は App 構造体が保持し、ここでは iPhone 用の
/// ViewModel（`PhoneModel`）を生成して各タブへ environment で渡す。
/// 生成パターンは Watch 側 `WatchRootView` と揃える（.task で一度だけ作る）。
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: PhoneModel?

    var body: some View {
        Group {
            if let model {
                TabView {
                    NavigationStack {
                        HomeView()
                    }
                    .tabItem { Label("ホーム", systemImage: "house.fill") }

                    NavigationStack {
                        HistoryView()
                    }
                    .tabItem { Label("履歴", systemImage: "list.bullet") }

                    NavigationStack {
                        AnalysisView()
                    }
                    .tabItem { Label("分析", systemImage: "chart.bar.fill") }

                    NavigationStack {
                        SettingsView()
                    }
                    .tabItem { Label("設定", systemImage: "gearshape.fill") }
                }
                .environment(model)
                .tint(PhonePalette.action)
            } else {
                ProgressView()
            }
        }
        .task {
            if model == nil {
                model = PhoneModel(appModel: appModel)
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}

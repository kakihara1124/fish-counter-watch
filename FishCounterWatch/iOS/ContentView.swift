import SwiftUI

/// iPhone 側のルート画面（4タブ：ホーム／履歴／分析／設定）。
///
/// 土台（`AppModel`）は App 構造体が保持し、ここでは iPhone 用の
/// ViewModel（`PhoneModel`）を生成して各タブへ environment で渡す。
/// 生成パターンは Watch 側 `WatchRootView` と揃える（.task で一度だけ作る）。
///
/// 外観はダーク固定（`preferredColorScheme(.dark)`）。背景は各画面が
/// `PhonePalette.bg`（濃紺）を自前で塗る一方、ナビゲーションタイトルや
/// フォーム部品などシステム描画の文字色はカラースキームに従うため、
/// ライトのままだと「黒文字が濃紺に同化する」事故になる（2026-12-10 実機確認で発覚）。
/// 画面全体のスキームをダークに強制することで、システム描画側も含めて
/// 常に明色の文字になるよう根本対策する。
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
                    .tabBarOpaqueBackground()

                    NavigationStack {
                        HistoryView()
                    }
                    .tabItem { Label("履歴", systemImage: "list.bullet") }
                    .tabBarOpaqueBackground()

                    NavigationStack {
                        AnalysisView()
                    }
                    .tabItem { Label("分析", systemImage: "chart.bar.fill") }
                    .tabBarOpaqueBackground()

                    NavigationStack {
                        SettingsView()
                    }
                    .tabItem { Label("設定", systemImage: "gearshape.fill") }
                    .tabBarOpaqueBackground()
                }
                .environment(model)
                .tint(PhonePalette.action)
                // タブバーの不透明化は各タブのコンテンツ側に付けた
                // `tabBarOpaqueBackground()`（下記）が担う。TabView 自体への
                // toolbarBackground は iOS 26 では無効（no-op）なため付けない。
                // App 起動時の UITabBarAppearance 設定も併用している
                // （FishCounterWatchApp.configureTabBarAppearance）。
            } else {
                ProgressView()
            }
        }
        .preferredColorScheme(.dark)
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

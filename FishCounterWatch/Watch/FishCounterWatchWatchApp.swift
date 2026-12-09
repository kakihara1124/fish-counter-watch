import SwiftUI
import SwiftData

/// Apple Watch アプリのエントリポイント。
///
/// 土台（`AppModel`）をここで1つ生成し、アプリの生存期間中ずっと保持する。
/// `SyncCoordinator` の所有者を AppModel に一本化する設計（レビュー N-1）の
/// 起点がこの `@State` であり、外すと同期が無音で止まるため注意すること。
///
/// 操作は Series 8 前提（タップのみ。ダブルタップには依存しない）。
@main
struct FishCounterWatchWatchApp: App {
    @State private var appModel = AppModel()

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(appModel)
                .modelContainer(appModel.container)
        }
    }
}

import SwiftUI
import SwiftData
import UIKit

/// iPhone アプリのエントリポイント。
///
/// 土台（`AppModel`）をここで1つ生成し、アプリの生存期間中ずっと保持する。
/// `SyncCoordinator` の所有者を AppModel に一本化する設計（レビュー N-1）の
/// 起点がこの `@State` であり、外すと同期が無音で止まるため注意すること。
@main
struct FishCounterWatchApp: App {
    @State private var appModel = AppModel()

    init() {
        Self.configureTabBarAppearance()
    }

    /// タブバーを不透明にする（デザインのサーフェス色で塗りつぶす）。
    ///
    /// iOS 26 の浮動タブバー（Liquid Glass）は背後のコンテンツが透け、
    /// バーチャート等の色がアイコンの後ろに滲む（2026-12-10 実機確認で発覚）。
    /// SwiftUI の `toolbarBackground(_:for: .tabBar)` では浮動バーの
    /// 透けが解消しなかったため、UIKit の Appearance で不透明背景を
    /// 強制する（standard／scrollEdge の両方に同じ外観を設定）。
    private static func configureTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        // PhonePalette.surface（#1A2A44）。PhonePalette は SwiftUI 側の
        // 定義のため、ここでは同値を UIColor で直接指定する。
        appearance.backgroundColor = UIColor(
            red: 0x1A / 255, green: 0x2A / 255, blue: 0x44 / 255, alpha: 1
        )
        appearance.backgroundEffect = nil
        // PhonePalette.border（#2B3B55）を上端の境界線として使う。
        appearance.shadowColor = UIColor(
            red: 0x2B / 255, green: 0x3B / 255, blue: 0x55 / 255, alpha: 1
        )
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appModel)
                .modelContainer(appModel.container)
        }
    }
}

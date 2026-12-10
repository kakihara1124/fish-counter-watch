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
    /// バーチャート等の色がアイコンの後ろに滲む（2026-12-10 実機ベース確認で発覚）。
    ///
    /// 注意： ここで設定する `UITabBar.appearance()`（プロキシ）は、
    /// SwiftUI の TabView が生成するバーには iOS 26 では効かないことが
    /// 実測で分かっている（プロキシ経由の backgroundColor 等は全て無視される）。
    /// 実際に効くのは `TabBarAppearanceConfigurator`（下記）がバー実物に
    /// 直接設定する standardAppearance / scrollEdgeAppearance であり、
    /// このプロキシ設定は UIKit 製画面が将来混ざった場合の保険として残す。
    private static func configureTabBarAppearance() {
        UITabBar.appearance().standardAppearance = Self.opaqueTabBarAppearance
        UITabBar.appearance().scrollEdgeAppearance = Self.opaqueTabBarAppearance
    }

    /// 不透明なタブバー外観（PhonePalette.surface #1A2A44 で塗りつぶし）。
    /// プロキシ設定とバー実物への直接設定で同じ値を共有する。
    static var opaqueTabBarAppearance: UITabBarAppearance {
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
        return appearance
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appModel)
                .modelContainer(appModel.container)
        }
    }
}

/// SwiftUI の TabView が生成した UITabBar 実物に、不透明な外観を直接設定する。
///
/// iOS 26 では `UITabBar.appearance()` プロキシも SwiftUI の
/// `toolbarBackground(_:for: .tabBar)` も、TabView の浮動バー（Liquid Glass）
/// の透けには効かない（2026-12-10 シミュレータ撮影で3方式とも実測）。
/// バー実物の standardAppearance / scrollEdgeAppearance を差し替える
/// ことが UIKit 製 UITabBarController での確立した手順であり、
/// SwiftUI の TabView も内部は UITabBarController のため、実物への
/// 直接設定で同じ効果を狙う。TabView の `.background` に置いて使う。
struct TabBarAppearanceConfigurator: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // 階層に組み込まれた後にバー実物を探すため、次のランループで適用する。
        DispatchQueue.main.async {
            Self.applyAppearance(from: uiView)
        }
    }

    private static func applyAppearance(from view: UIView) {
        var ancestor: UIView? = view
        while let current = ancestor {
            if let tabBar = findTabBar(in: current) {
                configure(tabBar)
                return
            }
            ancestor = current.superview
        }
        if let window = view.window, let tabBar = findTabBar(in: window) {
            configure(tabBar)
        }
    }

    private static func findTabBar(in root: UIView) -> UITabBar? {
        if let tabBar = root as? UITabBar { return tabBar }
        for subview in root.subviews {
            if let tabBar = findTabBar(in: subview) { return tabBar }
        }
        return nil
    }

    private static func configure(_ tabBar: UITabBar) {
        let appearance = FishCounterWatchApp.opaqueTabBarAppearance
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
    }
}

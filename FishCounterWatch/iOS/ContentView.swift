import SwiftUI
import UIKit

/// iPhone 側のルート画面（4タブ：ホーム／履歴／分析／設定）。
///
/// 土台（`AppModel`）は App 構造体が保持し、ここでは iPhone 用の
/// ViewModel（`PhoneModel`）を生成して各タブへ environment で渡す。
/// 生成パターンは Watch 側 `WatchRootView` と揃える（.task で一度だけ作る）。
///
/// 外観はダーク固定（`preferredColorScheme(.dark)`）。背景は各画面が
/// `PhonePalette.bg`（濃紺）を自前で塗る一方、ナビゲーションタイトルや
/// フォーム部品などシステム描画の文字色はカラースキームに従うため、
/// ライトのままだと「黒文字が濃紺に同化する」事故になる（2026-12-10 実機ベース確認で発覚）。
/// 画面全体のスキームをダークに強制することで、システム描画側も含めて
/// 常に明色の文字になるよう根本対策する。
///
/// タブバーの透け対策: iOS 26 の浮動タブバー（Liquid Glass）は、背景を
/// 不透明にする正攻法がことごとく効かない（`toolbarBackground`、
/// `UITabBar.appearance()` プロキシ、バー実物への appearance 直接設定を
/// 2026-12-10 のシミュレータ撮影で実測し、いずれも無効だった）。
/// そのため「バーの背後にコンテンツを描かない」方式に切り替える:
/// 各タブのコンテンツにバー帯域ぶんの下部パディングを入れ、バーの
/// 背景には TabView 背後の単色（PhonePalette.bg）だけが見えるように
/// する。ガラス越しに見えるのは一様な濃紺のみとなり、透けは実質消える。
/// パディング量は `TabBarClearanceMeasurer` がバー実物の位置から実測する。
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: PhoneModel?
    /// 浮動タブバーの上端までに必要な下部クリアランス（pt）。
    /// 初期値は Face ID 機のバー帯域に合わせた概算で、表示後に
    /// `TabBarClearanceMeasurer` の実測値で更新される。
    @State private var tabBarClearance: CGFloat = 120

    var body: some View {
        Group {
            if let model {
                TabView {
                    NavigationStack {
                        HomeView()
                    }
                    .tabItem { Label("ホーム", systemImage: "house.fill") }
                    .padding(.bottom, tabBarClearance)

                    NavigationStack {
                        HistoryView()
                    }
                    .tabItem { Label("履歴", systemImage: "list.bullet") }
                    .padding(.bottom, tabBarClearance)

                    NavigationStack {
                        AnalysisView()
                    }
                    .tabItem { Label("分析", systemImage: "chart.bar.fill") }
                    .padding(.bottom, tabBarClearance)

                    NavigationStack {
                        SettingsView()
                    }
                    .tabItem { Label("設定", systemImage: "gearshape.fill") }
                    .padding(.bottom, tabBarClearance)
                }
                .environment(model)
                .tint(PhonePalette.action)
                // バー帯域（パディングで空けた下部）に見えるのはこの単色だけにする。
                .background(PhonePalette.bg)
                .background(TabBarClearanceMeasurer(clearance: $tabBarClearance))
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

/// UITabBar 実物の上端位置を実測し、画面下端からの距離を返す計測ビュー。
///
/// 浮動バーの帯域は機種（ホームインジケータの有無等）で変わるため、
/// 固定値ではなく実物から測る。TabView の `.background` に置いて使う。
private struct TabBarClearanceMeasurer: UIViewRepresentable {
    @Binding var clearance: CGFloat

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // 階層に組み込まれレイアウトが済んだ後に測るため、次のランループで計測する。
        DispatchQueue.main.async {
            measure(from: uiView)
        }
    }

    private func measure(from view: UIView) {
        guard let window = view.window,
              let tabBar = Self.findTabBar(from: view),
              tabBar.bounds.height >= 20
        else { return }
        let frameInWindow = tabBar.convert(tabBar.bounds, to: window)
        // バー上端から画面下端までの距離＋わずかな余白が、背後に
        // コンテンツを描かないために必要なクリアランス。
        let needed = window.bounds.height - frameInWindow.minY + 6
        let clamped = min(max(needed, 56), 180)
        if abs(clamped - clearance) > 0.5 {
            clearance = clamped
        }
    }

    private static func findTabBar(from view: UIView) -> UITabBar? {
        var ancestor: UIView? = view
        while let current = ancestor {
            if let tabBar = findTabBar(in: current) { return tabBar }
            ancestor = current.superview
        }
        if let window = view.window {
            return findTabBar(in: window)
        }
        return nil
    }

    private static func findTabBar(in root: UIView) -> UITabBar? {
        if let tabBar = root as? UITabBar { return tabBar }
        for subview in root.subviews {
            if let tabBar = findTabBar(in: subview) { return tabBar }
        }
        return nil
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}

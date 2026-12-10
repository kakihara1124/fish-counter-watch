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
/// 背景にはアプリ背景色（PhonePalette.bg）だけが見えるようにする。
/// ガラス越しに見えるのは一様な濃紺のみとなり、透けは実質消える。
/// パディング量はホームインジケータ分のセーフエリアにバーの実高を
/// 加えた値で、`TabBarClearanceMeasurer` が実測して更新する
/// （UITabBar 実物の frame はカプセルより大きく、帯域の実測には使えない）。
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: PhoneModel?
    /// 浮動タブバーの上端までに必要な下部クリアランス（pt）。
    /// 初期値は Face ID 機の概算（セーフエリア34＋バー実高78）で、
    /// 表示後に `TabBarClearanceMeasurer` の実測値で更新される。
    @State private var tabBarClearance: CGFloat = 112

    var body: some View {
        ZStack {
            // バー帯域を含む画面全体の地色。バー背後に見えるのはこの色だけ。
            PhonePalette.bg.ignoresSafeArea()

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
                    .background(TabBarClearanceMeasurer(clearance: $tabBarClearance))
                } else {
                    ProgressView()
                }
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

/// 下部クリアランスを実測して更新する計測ビュー。
///
/// クリアランス = 画面下端のセーフエリア（ホームインジケータ分）＋
/// 浮動バー本体の実高（約78pt）。バー帯域は機種で変わるのは主に
/// セーフエリア分なので、window の safeAreaInsets から組み立てる。
/// TabView の `.background` に置いて使う。
private struct TabBarClearanceMeasurer: UIViewRepresentable {
    @Binding var clearance: CGFloat

    /// 浮動バー本体（カプセル）の実高と上下マージンの概算。
    private static let barHeight: CGFloat = 78

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // window に載ってからでないとセーフエリアが確定しないため、
        // 次のランループで計測する。
        DispatchQueue.main.async {
            measure(from: uiView)
        }
    }

    private func measure(from view: UIView) {
        guard let window = view.window else { return }
        let needed = window.safeAreaInsets.bottom + Self.barHeight
        let clamped = min(max(needed, 70), 140)
        if abs(clamped - clearance) > 0.5 {
            clearance = clamped
        }
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}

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
/// ライトのままだと「黒文字が濃紺に同化する」事故になる（2026-12-10 実機ベース確認で発覚）。
/// 画面全体のスキームをダークに強制することで、システム描画側も含めて
/// 常に明色の文字になるよう根本対策する。
///
/// タブバーの透け対策: iOS 26 の浮動タブバー（Liquid Glass）は、背景を
/// 不透明にする正攻法がことごとく効かない（`toolbarBackground`、
/// `UITabBar.appearance()` プロキシ、バー実物への appearance 直接設定を
/// 2026-12-10 のシミュレータ撮影で実測し、いずれも無効だった）。
/// そのため「バーの背後にコンテンツを描かない」方式にする:
/// - バー帯域そのものは、タブコンテンツのセーフエリアとしてシステムが
///   既に予約している（実測: 帯域＋下記パディング＝コンテンツ下端位置）
/// - 問題はスクロールビューがそのセーフエリアへ描画をはみ出させることで、
///   各タブのスタックに小さな下部パディングを入れてはみ出しを止める
/// - 帯域の地色は、タブ内に置いた `PhonePalette.bg.ignoresSafeArea()` で
///   塗る（ルートに置いてもタブホストの黒背景に覆われるため、タブ内で塗る）
/// ガラス越しに見えるのは一様な濃紺のみとなり、透けは実質消える。
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: PhoneModel?

    /// スクロールビューのはみ出し描画を止めるための下部パディング。
    /// バー帯域はシステムのセーフエリアが確保済みなので、余白は
    /// わずかでよい（実測で帯域＋12pt＝カプセル上端の少し上に一致）。
    private let tabBarClearance: CGFloat = 12

    var body: some View {
        Group {
            if let model {
                TabView {
                    tabRoot {
                        HomeView()
                    }
                    .tabItem { Label("ホーム", systemImage: "house.fill") }

                    tabRoot {
                        HistoryView()
                    }
                    .tabItem { Label("履歴", systemImage: "list.bullet") }

                    tabRoot {
                        AnalysisView()
                    }
                    .tabItem { Label("分析", systemImage: "chart.bar.fill") }

                    tabRoot {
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
        .preferredColorScheme(.dark)
        .task {
            if model == nil {
                model = PhoneModel(appModel: appModel)
            }
        }
    }

    /// 各タブの土台。地色（セーフエリア込みで全面）＋スタック＋
    /// バー帯域へのはみ出し防止パディング、をひとまとめにする。
    private func tabRoot<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            PhonePalette.bg.ignoresSafeArea()
            NavigationStack {
                content()
            }
            .padding(.bottom, tabBarClearance)
        }
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}

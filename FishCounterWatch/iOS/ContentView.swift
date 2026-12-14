import SwiftUI
import FishingCore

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
/// タブバーは自前実装（2026-12-12、E案・原則6「標準部品をそのまま
/// 出さない」）: iOS 26 の浮いたカプセル型タブバー＋選択中ピルは使わず、
/// 地に固定したフラットなバーにし、選択中は銀青の文字・アイコンだけで示す。
/// システムのタブバーは `.toolbarVisibility(.hidden, for: .tabBar)` で隠し、
/// 選択状態は `TabView(selection:)` で管理する。コンテンツ側はバーの
/// 高さ分の下部パディングでバーの下に潜らないようにする（かつての
/// 「バー帯域にコンテンツを描かない」対策を自前バーの寸法で引き継ぐ）。
///
/// バーの下端はセーフエリア（ホームインジケータ帯域）まで面色が届く。
/// バー本体の高さにインジケータ帯域ぶんのスペーサーを足すと、帯域は
/// バーの地で埋まるうえにスペーサーと二重計上になり、ラベルの下に
/// 大きな空白が空いて「浮いて」見える（2026-12-12 実機フィードバック
/// 項目17）。スペーサーは置かず、帯域ぶんはセーフエリア側の広がりに
/// 任せる（空白は標準タブバーと同じインジケータ帯域のみになる）。
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: PhoneModel?
    @State private var selectedTab = 0
    /// 初回案内のゲート。初回起動時のみタブの代わりに案内を出し、
    /// 完了／スキップでタブへ進む。
    @State private var showsOnboarding: Bool

    init() {
        _showsOnboarding = State(initialValue: Self.shouldShowOnboardingAtLaunch())
    }

    /// 起動時に初回案内を出すかどうか（起動時に一度だけ判定する）。
    ///
    /// フラグに関する判定そのものは FishingCore の `OnboardingGate`
    /// （純関数・単体テスト済み）に委ね、ここでは入力の用意と
    /// DEBUG の起動引数上書きだけを担う。
    ///
    /// 既存ユーザー（アップグレード前から使っていた端末）は、初回起動日が
    /// 既に記録済みであることで判別し、案内を出さず完了扱いに寄せる
    /// （中-3 対応）。この判定は PhoneModel／SubscriptionManager が
    /// 初回起動日を解決（＝未記録なら書き込み）するより前に行う必要が
    /// あるため、`init` のこの位置で一度だけ行う。
    ///
    /// DEBUG のみ起動引数で上書きする（Release には影響させない）:
    /// - `-UITestSeed` があるときはゲートを素通りする
    ///   （既存の撮影 UI テストを壊さないため）
    /// - `-OnboardingPreview` があるときは完了済みでも強制表示する
    ///   （オンボーディングの UI テスト用）
    private static func shouldShowOnboardingAtLaunch() -> Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-OnboardingPreview") { return true }
        if arguments.contains("-UITestSeed") { return false }
        #endif
        let store = OnboardingStore()
        let hasExistingFirstLaunchDate =
            FirstLaunchStore.makeDefault().existingFirstLaunchDate() != nil
        if hasExistingFirstLaunchDate && !store.isCompleted {
            // 既存ユーザーは完了扱いに寄せ、次回以降も判定を安定させる。
            store.markCompleted()
        }
        return OnboardingGate.shouldShow(
            isCompleted: store.isCompleted,
            hasExistingFirstLaunchDate: hasExistingFirstLaunchDate
        )
    }

    /// 自前タブバーの高さ（ホームインジケータ分を除く）。
    private let tabBarHeight: CGFloat = 54
    /// コンテンツがバーの下に潜らないための下部パディング
    /// （バー本体 54＋罫線 1＋バー上端との余白 9。セーフエリア基準で
    /// 数えるため、インジケータ帯域ぶんはここに含めない）。
    private let tabBarClearance: CGFloat = 64

    private let tabs: [(label: String, systemImage: String)] = [
        ("ホーム", "house.fill"),
        ("履歴", "list.bullet"),
        ("分析", "chart.bar.fill"),
        ("設定", "gearshape.fill"),
    ]

    var body: some View {
        Group {
            if showsOnboarding {
                OnboardingView {
                    showsOnboarding = false
                }
            } else if let model {
                ZStack(alignment: .bottom) {
                    TabView(selection: $selectedTab) {
                        tabRoot { HomeView() }.tag(0)
                        tabRoot { HistoryView() }.tag(1)
                        tabRoot { AnalysisView() }.tag(2)
                        tabRoot { SettingsView() }.tag(3)
                    }
                    .environment(model)
                    .tint(PhonePalette.action)

                    tabBar
                }
            } else {
                ProgressView()
            }
        }
        .preferredColorScheme(.dark)
        .task {
            if model == nil {
                model = PhoneModel(appModel: appModel)
            }
            // §4.3 取得タイミング2: アプリ起動時に当日＋翌日分の潮データを先読みする。
            model?.prefetchTidesIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // §4.3 取得タイミング2: フォアグラウンド復帰時も先読みする
            // （キャッシュ済みなら通信は発生しない）。
            if newPhase == .active {
                model?.prefetchTidesIfNeeded()
            }
        }
    }

    /// 自前タブバー。地（surface）に固定し、上端の 1px 罫線で区切る。
    /// 選択中は緑、それ以外は補助色。ピルや浮いたカプセルは使わない。
    private var tabBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(PhonePalette.border)
                .frame(height: 1)
            HStack(spacing: 0) {
                ForEach(tabs.indices, id: \.self) { index in
                    Button {
                        selectedTab = index
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tabs[index].systemImage)
                                .font(.system(size: 19))
                            Text(tabs[index].label)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(
                            selectedTab == index ? PhonePalette.action : PhonePalette.textSub
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: tabBarHeight)
            // ホームインジケータの帯域はスペーサーで埋めない（項目17:
            // 二重計上でラベル下に大きな空白が空く）。帯域ぶんは
            // バーの地（背景）がセーフエリア側へ広がって埋める。
        }
        .background(PhonePalette.surface)
    }

    /// 各タブの土台。地色（セーフエリア込みで全面）＋スタック＋
    /// バーへのはみ出し防止パディング、をひとまとめにする。
    private func tabRoot<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            PhonePalette.bg.ignoresSafeArea()
            NavigationStack {
                content()
            }
            .toolbarVisibility(.hidden, for: .tabBar)
            .padding(.bottom, tabBarClearance)
        }
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}

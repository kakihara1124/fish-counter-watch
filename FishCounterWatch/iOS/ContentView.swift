import SwiftUI

/// iPhone 側のルート画面（フェーズA-1 時点のプレースホルダ）。
///
/// 履歴・分析・設定の各タブは後続フェーズ（フェーズA-2）で実装する。
/// ここでは土台の接続確認として、同期の保留状態だけを表示する。
struct ContentView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Fish Counter Watch")
                .font(.title2.bold())
            Text("iPhone 側の画面（履歴・分析・設定）は次のフェーズで実装します。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if appModel.syncCoordinator.hasPendingRecords {
                Text("未同期 \(appModel.syncCoordinator.pendingCount) 件")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else {
                Text("同期データは最新です")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let startupError = appModel.startupError {
                Text("ストアを開けなかったため、記録は保存されません（\(startupError)）")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .padding()
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}

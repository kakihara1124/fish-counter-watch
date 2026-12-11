import WidgetKit
import SwiftUI
import FishingCore

/// W0 文字盤コンプリケーション（WidgetKit Extension）。
///
/// 表示値の決定は FishingCore の `ComplicationDisplay` が済ませており、
/// Watch アプリが App Group の UserDefaults へ書いたスナップショット
/// （`ComplicationDisplayData` の JSON）をここで読んで描くだけの薄い層。
///
/// 正直な制約（2026-12-10）: App Group は自動署名・プロビジョニングが
/// 実効化されて初めて Watch アプリと共有される。未実効化のビルドでは
/// スナップショットが読めず、下記のフォールバック表示（0匹）になる。
/// それを「動いた」とは言わない。実効化の手順は FishCounterWatch/README.md。
/// 更新タイミング: ヒット等のたびに Watch アプリが
/// `WidgetCenter.shared.reloadAllTimelines()` を要求するが、反映は
/// OS の予算制約で遅れる場合がある（技術設計書 §3.4: コンプリケーションは
/// 目安、正確な数はアプリ内）。
@main
struct FishCounterWidgetBundle: WidgetBundle {
    var body: some Widget {
        FishCounterWidget()
    }
}

struct FishCounterWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "FishCounterWidget",
            provider: ComplicationProvider()
        ) { entry in
            ComplicationView(entry: entry)
        }
        .configurationDisplayName("釣果カウンター")
        .description("現在の魚種の数を表示します")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

struct ComplicationEntry: TimelineEntry {
    let date: Date
    let data: ComplicationDisplayData
}

struct ComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry {
        ComplicationEntry(date: Date(), data: .fallback)
    }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(ComplicationEntry(date: Date(), data: Self.readSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let entry = ComplicationEntry(date: Date(), data: Self.readSnapshot())
        // 次回更新は Watch アプリからのリロード要求が主経路。
        // ポリシーは .never にせず、取りこぼし対策として1時間後の再読込を置く。
        let next = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    /// App Group のスナップショットを読む。読めなければフォールバック。
    static func readSnapshot() -> ComplicationDisplayData {
        guard let defaults = UserDefaults(suiteName: ComplicationSharing.groupIdentifier),
              let data = defaults.data(forKey: ComplicationSharing.snapshotKey),
              let decoded = ComplicationDisplayData.decoded(from: data) else {
            return .fallback
        }
        return decoded
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ComplicationEntry

    var body: some View {
        let data = entry.data
        switch family {
        case .accessoryCircular:
            VStack(spacing: 0) {
                Text("\(data.currentCount)")
                    .font(.system(size: 20, weight: .black))
                    .monospacedDigit()
                Text("匹")
                    .font(.system(size: 9))
            }
            .widgetAccentable()
        case .accessoryInline:
            if let name = data.speciesName {
                Text("\(name) \(data.currentCount)匹／合計\(data.totalCount)")
            } else {
                Text("釣果カウンター")
            }
        default: // .accessoryRectangular
            VStack(alignment: .leading, spacing: 1) {
                Text(data.speciesName ?? "釣果カウンター")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(data.currentCount)")
                        .font(.system(size: 22, weight: .black))
                        .monospacedDigit()
                    Text("匹")
                        .font(.system(size: 10))
                    Text("合計 \(data.totalCount)匹")
                        .font(.system(size: 10))
                }
            }
            .widgetAccentable()
        }
    }
}

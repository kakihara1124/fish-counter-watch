import SwiftUI
import FishingCore

/// 分析タブ（フェーズA：基本集計のみ）。
///
/// KPI（釣行数／総匹数／1回平均／自己ベスト）、魚種別（累計・構成比）、
/// 月別推移、時間帯別。集計は FishingCore の `TripAnalytics`（純関数）が担い、
/// ここは表示に徹する。
///
/// 原則: 予測・断定・おすすめは出さない。事実と分布だけを並べる。
/// 数字には単位（匹・回）を付け、見出しに母数注記（n= 等）は付けない
/// （2026-12-12 ユーザー指示）。釣行3回未満の分布表示は
/// 「データが貯まると表示されます」にする。
/// 潮まわり別・クロス集計などの条件分析はフェーズB。
struct AnalysisView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        List {
            kpiSection
            if !FeatureGate.canUseAnalysis(plan: model.entitlement.plan) {
                lockedSection
            } else if summary.tripCount >= 3 {
                speciesSection
                monthlySection
                hourlySection
            } else {
                Section {
                    Text("データが貯まると表示されます（現在 釣行 \(summary.tripCount) 回）")
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                        .phoneListRow()
                } header: {
                    Text("内訳").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.bg)
        .navigationTitle("分析")
        .onAppear { model.reload() }
        .refreshable { model.reload() }
    }

    // MARK: - 集計（Domain の純関数へ委譲）

    private var finishedTrips: [Trip] { model.finishedTrips }

    private var allHits: [Hit] {
        finishedTrips.flatMap { model.validHits(for: $0.id) }
    }

    private var summary: TripAnalytics.Summary {
        TripAnalytics.summary(trips: finishedTrips, hits: allHits)
    }

    // MARK: - プランでロックされた内訳（プロのみ）

    /// フリー／スタンダードでは内訳（魚種別・月別・時間帯別）を出さず、
    /// サンプル＋ロック表示で価値を示してから誘導する（要件のゲーティングUI）。
    /// KPI（総数系）はフリーでも見られるため、上に残している。
    private var lockedSection: some View {
        Section {
            ForEach(["魚種別の集計", "月別推移", "時間帯別の分布"], id: \.self) { title in
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(PhonePalette.textSub)
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                    Spacer()
                    Text("プロ")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PhonePalette.textSub)
                }
                .phoneListRow()
            }
        } header: {
            Text("内訳").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("内訳の分析はプロで使えます。プランの変更は設定タブからできます。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - KPI

    private var kpiSection: some View {
        Section {
            HStack(spacing: 12) {
                kpiCell("釣行数", "\(summary.tripCount)", "回")
                kpiCell("総匹数", "\(summary.totalCount)", "匹")
            }
            .phoneListRow()
            .listRowSeparator(.hidden)
            HStack(spacing: 12) {
                kpiCell("1回平均", String(format: "%.1f", summary.averagePerTrip), "匹")
                kpiCell("自己ベスト", "\(summary.bestTripCount)", "匹")
            }
            .phoneListRow()
            .listRowSeparator(.hidden)
        } header: {
            Text("実績").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    private func kpiCell(_ label: String, _ value: String, _ unit: String) -> some View {
        // 箱の中に箱を入れない（E案・原則2）: セルに面色の小カードは付けず、
        // セクションの面の上に直接置く。カード内の横区切り線は付けない
        // （2026-12-12 実機フィードバック項目18: 以前はセルの下線と
        // 行の区切り線が重なり、真ん中に線が二重に見えた。ユーザー指示で
        // 実績カード内の横線は全て無しに統一）。
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(PhoneType.label)
                .tracking(PhoneType.labelTracking)
                .foregroundStyle(PhonePalette.textSub)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(PhoneType.kpiNumber)
                    .tracking(PhoneType.kpiNumberTracking)
                    .monospacedDigit()
                    .foregroundStyle(PhonePalette.text)
                Text(unit)
                    .font(PhoneType.label)
                    .tracking(PhoneType.labelTracking)
                    .foregroundStyle(PhonePalette.textSub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    // MARK: - 魚種別

    private var speciesSection: some View {
        let breakdown = TripAnalytics.speciesBreakdown(hits: allHits)
        let maxCount = breakdown.map(\.count).max() ?? 0
        return Section {
            if breakdown.isEmpty {
                Text("まだ記録がありません。")
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(breakdown, id: \.speciesID) { row in
                    FlatBarRow(
                        label: model.name(for: row.speciesID),
                        value: row.count,
                        maxValue: maxCount,
                        trailing: String(format: "%.0f%%", row.share * 100),
                        valueText: "\(row.count)匹"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("魚種別").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 月別

    private var monthlySection: some View {
        let monthly = TripAnalytics.monthly(trips: finishedTrips, hits: allHits)
        let maxCount = monthly.map(\.totalCount).max() ?? 0
        return Section {
            if monthly.isEmpty {
                Text("まだ記録がありません。")
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(monthly.enumerated()), id: \.offset) { _, bucket in
                    FlatBarRow(
                        label: "\(bucket.year)/\(bucket.month)",
                        value: bucket.totalCount,
                        maxValue: maxCount,
                        trailing: "\(bucket.tripCount)回",
                        valueText: "\(bucket.totalCount)匹"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("月別推移").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 時間帯別

    private var hourlySection: some View {
        let hourly = TripAnalytics.hourly(hits: allHits)
        let maxCount = hourly.map(\.count).max() ?? 0
        return Section {
            ForEach(hourly, id: \.hour) { bucket in
                FlatBarRow(
                    label: "\(bucket.hour)時",
                    value: bucket.count,
                    maxValue: maxCount,
                    valueText: "\(bucket.count)匹"
                )
                .phoneListRow()
            }
        } header: {
            Text("時間帯別").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }
}

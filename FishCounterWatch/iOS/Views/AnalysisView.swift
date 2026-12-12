import SwiftUI
import FishingCore

/// 分析タブ。
///
/// KPI（釣行数／総匹数／1回平均／自己ベスト）、魚種別（累計・構成比）、
/// 月別推移、時間帯別に加え、フェーズB-2 の高度分析（潮まわり別、
/// 転流点まわりの分布、潮×時間帯クロス集計、場所別、日別、
/// 同じ条件の釣行、サイズ記録）と、釣行内リズム分析（ペース、
/// ラッシュ区間、沈黙時間。プロ分析の追加分）。集計は FishingCore の
/// `TripAnalytics` / `TideAnalytics` / `TripRhythmAnalytics`（純関数）が
/// 担い、ここは表示に徹する。
///
/// 原則: 予測・断定・おすすめは出さない。事実と分布だけを並べる。
/// 数字には単位（匹・回・cm 等）を付け、見出しに母数注記（n= 等）は
/// 付けない（2026-12-12 ユーザー指示）。釣行3回未満の分布表示は
/// 「データが貯まると表示されます」にする。
struct AnalysisView: View {
    @Environment(PhoneModel.self) private var model
    @AppStorage(PhoneSettingsKey.sizeUnit) private var sizeUnit: SizeUnit = .centimeter

    var body: some View {
        List {
            kpiSection
            if !FeatureGate.canUseAnalysis(plan: model.entitlement.plan) {
                lockedSection
            } else {
                // リズム系（ペース／ラッシュ区間／沈黙時間）とカルテ導線は
                // 「データが薄い初期でも効く」ことが採用理由（§4.7）のため、
                // 分布系の「釣行3回以上」ゲートの外に置き、釣行1回から出す
                // （レビュー中-3 対応）。
                if summary.tripCount >= 1 {
                    paceSection
                    rushSection
                    silenceSection
                    carteSection
                }
                if summary.tripCount >= 3 {
                    speciesSection
                    monthlySection
                    hourlySection
                    tideNameSection
                    turningPointSection
                    tidePhaseSection
                    placeSection
                    dailySection
                    similarSection
                    sizeBestSection
                    tideAttributionSection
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
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.bg)
        .navigationTitle("分析")
        .navigationDestination(for: UUID.self) { tripID in
            TripDetailView(tripID: tripID)
        }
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

    /// フィールド種別が管理釣り場（pond）のフィールド ID 集合。
    /// 潮分析の除外判定は Domain 側がこの集合で行う（種別解決は表示側の責務）。
    private var pondFieldIDs: Set<UUID> {
        Set(model.fields.filter { $0.kind == .pond }.map(\.id))
    }

    // MARK: - プランでロックされた内訳（プロのみ）

    /// フリー／スタンダードでは内訳（魚種別・月別・時間帯別）を出さず、
    /// サンプル＋ロック表示で価値を示してから誘導する（要件のゲーティングUI）。
    /// KPI（総数系）はフリーでも見られるため、上に残している。
    private var lockedSection: some View {
        Section {
            ForEach(["魚種別の集計", "月別推移", "時間帯別の分布", "潮まわり別の集計", "場所別の集計"], id: \.self) { title in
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
                kpiCell("1回平均", String(format: "%.1f", summary.averagePerTrip), "匹／回")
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

    // MARK: - ペース（経過時間。プロ分析の追加分）

    private var paceSection: some View {
        let totals = TripRhythmAnalytics.elapsedHourTotals(
            trips: finishedTrips, hits: allHits)
        let maxCount = totals.map(\.totalCount).max() ?? 0
        return Section {
            if totals.isEmpty {
                Text("データが貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(totals, id: \.elapsedHour) { bucket in
                    FlatBarRow(
                        label: "開始\(bucket.elapsedHour + 1)時間目",
                        value: bucket.totalCount,
                        maxValue: maxCount,
                        trailing: "\(bucket.tripCount)回",
                        valueText: "\(bucket.totalCount)匹"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("ペース").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - ラッシュ区間（プロ分析の追加分）

    private var rushSection: some View {
        let distribution = TripRhythmAnalytics.rushDurationDistribution(
            trips: finishedTrips, hits: allHits)
        let total = distribution.map(\.count).reduce(0, +)
        let maxCount = distribution.map(\.count).max() ?? 0
        return Section {
            if total == 0 {
                Text("ラッシュ区間が貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(distribution.enumerated()), id: \.offset) { _, bucket in
                    FlatBarRow(
                        label: Self.durationBucketLabel(bucket),
                        value: bucket.count,
                        maxValue: maxCount,
                        valueText: "\(bucket.count)区間"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("ラッシュ区間").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("ラッシュ区間は、間隔15分以内で3匹以上続いた区間です。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 沈黙時間（プロ分析の追加分）

    private var silenceSection: some View {
        let distribution = TripRhythmAnalytics.longestSilenceDistribution(
            trips: finishedTrips, hits: allHits)
        let total = distribution.map(\.count).reduce(0, +)
        let maxCount = distribution.map(\.count).max() ?? 0
        return Section {
            if total == 0 {
                Text("ヒットのある釣行が貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(distribution.enumerated()), id: \.offset) { _, bucket in
                    FlatBarRow(
                        label: Self.durationBucketLabel(bucket),
                        value: bucket.count,
                        maxValue: maxCount,
                        valueText: "\(bucket.count)釣行"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("沈黙時間").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("釣行ごとに、ヒットの無かった最長の区間の長さです。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    /// 長さ分布バケットの表示ラベル（例: "10分未満" / "10〜20分" / "30分以上"）。
    private static func durationBucketLabel(
        _ bucket: TripRhythmAnalytics.DurationBucket
    ) -> String {
        let lower = shortDurationText(bucket.lowerBound)
        if bucket.lowerBound == 0, let upper = bucket.upperBound {
            return "\(shortDurationText(upper))未満"
        }
        if let upper = bucket.upperBound {
            return "\(lower)〜\(shortDurationText(upper))"
        }
        return "\(lower)以上"
    }

    /// 分布ラベル用の短い時間表記（"10分" / "1時間" / "2時間"）。
    private static func shortDurationText(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        if minutes >= 60 {
            return minutes % 60 == 0
                ? "\(minutes / 60)時間"
                : "\(minutes / 60)時間\(minutes % 60)分"
        }
        return "\(minutes)分"
    }

    // MARK: - 潮まわり別（フェーズB-2）

    private var tideNameSection: some View {
        let breakdown = TideAnalytics.tideNameBreakdown(
            trips: finishedTrips, hits: allHits, pondFieldIDs: pondFieldIDs)
        let maxCount = breakdown.map(\.totalCount).max() ?? 0
        return Section {
            if breakdown.isEmpty {
                Text("潮データのある釣行が貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(breakdown, id: \.tideName) { row in
                    FlatBarRow(
                        label: row.tideName,
                        value: row.totalCount,
                        maxValue: maxCount,
                        trailing: "\(row.tripCount)回・平均 \(String(format: "%.1f", row.averagePerTrip))匹／回",
                        valueText: "\(row.totalCount)匹"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("潮まわり別").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 転流点まわり（フェーズB-2）

    private var turningPointSection: some View {
        let distribution = TideAnalytics.turningPointDistribution(
            trips: finishedTrips, hits: allHits, pondFieldIDs: pondFieldIDs)
        // 範囲外（最も近い転流点から3時間半を超える）ヒットは分布に出ないため、
        // 黙って捨てず事実として件数を併記する（中-2）。
        let outOfRangeCount = TideAnalytics.turningPointOutOfRangeCount(
            trips: finishedTrips, hits: allHits, pondFieldIDs: pondFieldIDs)
        let hasData = distribution.contains { $0.count > 0 }
        let maxCount = distribution.map(\.count).max() ?? 0
        return Section {
            if !hasData && outOfRangeCount == 0 {
                Text("潮データのある釣行が貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach([TideEventKind.high, TideEventKind.low], id: \.self) { kind in
                    let buckets = distribution.filter { $0.eventKind == kind && $0.count > 0 }
                    if !buckets.isEmpty {
                        Text(kind == .high ? "満潮まわり" : "干潮まわり")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PhonePalette.text)
                            .phoneListRow()
                        ForEach(buckets, id: \.offsetHour) { bucket in
                            FlatBarRow(
                                label: Self.turningPointLabel(bucket.offsetHour),
                                value: bucket.count,
                                maxValue: maxCount,
                                valueText: "\(bucket.count)匹"
                            )
                            .phoneListRow()
                        }
                    }
                }
                if outOfRangeCount > 0 {
                    Text("転流点から3時間半を超えるヒット \(outOfRangeCount)匹")
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                        .phoneListRow()
                }
            }
        } header: {
            Text("転流点まわり").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    /// 転流点からの中心オフセットの表示ラベル（バケットは中心±30分の1時間幅）。
    private static func turningPointLabel(_ offsetHour: Int) -> String {
        switch offsetHour {
        case 0: return "前後30分"
        case let hour where hour < 0: return "\(-hour)時間前"
        default: return "\(offsetHour)時間後"
        }
    }

    // MARK: - 潮の動きと時間帯（フェーズB-2）

    private var tidePhaseSection: some View {
        let matrix = TideAnalytics.tidePhaseHourlyMatrix(
            trips: finishedTrips, hits: allHits, pondFieldIDs: pondFieldIDs)
        // 表示するのは判定できた「上げ」「下げ」だけ（判定不能は潮の状態ではない）。
        let phases: [(phase: TideAnalytics.TidePhase, label: String)] = [
            (.rising, "上げ（干潮→満潮）"), (.falling, "下げ（満潮→干潮）"),
        ]
        let rows: [(label: String, hours: [(hour: Int, count: Int)], max: Int)] = phases.compactMap { item in
            guard let entry = matrix.first(where: { $0.phase == item.phase }) else { return nil }
            let hours = entry.hourlyCounts.enumerated()
                .filter { $0.element > 0 }
                .map { (hour: $0.offset, count: $0.element) }
            return (label: item.label, hours: hours, max: hours.map(\.count).max() ?? 0)
        }
        // 判定不能（スナップショットなし・範囲外）は上げ／下げに混ぜず、
        // 黙って捨てずに件数を事実として併記する（中-2）。
        let unknownCount = matrix.first { $0.phase == .unknown }?
            .hourlyCounts.reduce(0, +) ?? 0
        let hasData = rows.contains { !$0.hours.isEmpty }
        return Section {
            if !hasData && unknownCount == 0 {
                Text("潮データのある釣行が貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    if !row.hours.isEmpty {
                        Text(row.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PhonePalette.text)
                            .phoneListRow()
                        ForEach(row.hours, id: \.hour) { item in
                            FlatBarRow(
                                label: "\(item.hour)時",
                                value: item.count,
                                maxValue: row.max,
                                valueText: "\(item.count)匹"
                            )
                            .phoneListRow()
                        }
                    }
                }
                if unknownCount > 0 {
                    Text("潮の動きを判定できないヒット \(unknownCount)匹")
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                        .phoneListRow()
                }
            }
        } header: {
            Text("潮の動きと時間帯").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 場所別（フェーズB-2）

    private var placeSection: some View {
        let breakdown = TideAnalytics.placeBreakdown(trips: finishedTrips, hits: allHits)
        let maxCount = breakdown.map(\.totalCount).max() ?? 0
        return Section {
            if breakdown.isEmpty {
                Text("まだ記録がありません。")
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(breakdown.enumerated()), id: \.offset) { _, row in
                    FlatBarRow(
                        label: row.placeID.map { model.placeNames[$0] ?? "場所" } ?? "場所未設定",
                        value: row.totalCount,
                        maxValue: maxCount,
                        trailing: "\(row.tripCount)回・平均 \(String(format: "%.1f", row.averagePerTrip))匹／回",
                        valueText: "\(row.totalCount)匹"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("場所別").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 日別（フェーズB-2）

    private var dailySection: some View {
        // 実績カレンダーのリスト表現: 直近14日分を新しい順に並べる。
        let daily = TideAnalytics.dailyCalendar(trips: finishedTrips, hits: allHits)
            .suffix(14).reversed()
        let maxCount = daily.map(\.totalCount).max() ?? 0
        return Section {
            if daily.isEmpty {
                Text("まだ記録がありません。")
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(daily.enumerated()), id: \.offset) { _, day in
                    FlatBarRow(
                        label: "\(day.month)/\(day.day)",
                        value: day.totalCount,
                        maxValue: maxCount,
                        trailing: "\(day.tripCount)回",
                        valueText: "\(day.totalCount)匹"
                    )
                    .phoneListRow()
                }
            }
        } header: {
            Text("日別").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 同じ条件の釣行（フェーズB-2）

    private var similarSection: some View {
        let reference = finishedTrips.max(by: { $0.startedAt < $1.startedAt })
        let facts = reference.map {
            TideAnalytics.similarTrips(
                reference: $0, trips: finishedTrips, hits: allHits, pondFieldIDs: pondFieldIDs)
        } ?? []
        return Section {
            if facts.isEmpty {
                Text("同じ条件の釣行が貯まると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(Array(facts.prefix(10).enumerated()), id: \.offset) { _, fact in
                    HStack(spacing: 8) {
                        Text(TripDateText.monthDay(fact.startedAt, timeZoneID: fact.timeZoneID))
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.text)
                        Text(fact.kind.phoneLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.textSub)
                        if let tideName = fact.tideName {
                            Text(tideName)
                                .font(.system(size: 13))
                                .foregroundStyle(PhonePalette.textSub)
                        }
                        Spacer()
                        Text("\(fact.totalCount)匹")
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.text)
                    }
                    .phoneListRow()
                }
            }
        } header: {
            Text("同じ条件の釣行").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 釣行カルテへの導線（プロ分析の追加分）

    /// 分析タブから自分の釣行カルテ（履歴詳細の潮汐グラフ＋リズム表示）へ
    /// 辿るための導線。新しい順に直近5件を出す。
    private var carteSection: some View {
        let recent = finishedTrips
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .prefix(5)
        return Section {
            ForEach(Array(recent), id: \.id) { trip in
                NavigationLink(value: trip.id) {
                    HStack(spacing: 8) {
                        Text(TripDateText.monthDay(trip.startedAt, timeZoneID: trip.timeZoneID))
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.text)
                        Text(trip.kind.phoneLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.textSub)
                        Spacer()
                        Text("\(model.totalCount(for: trip))匹")
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.text)
                    }
                }
                .phoneListRow()
            }
        } header: {
            Text("釣行カルテ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - サイズ記録（フェーズB-2）

    private var sizeBestSection: some View {
        let bests = TideAnalytics.sizeBests(hits: allHits)
        return Section {
            if bests.isEmpty {
                Text("サイズを記録すると表示されます")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                ForEach(bests, id: \.speciesID) { best in
                    HStack(spacing: 8) {
                        Text(model.name(for: best.speciesID))
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.text)
                        Spacer()
                        Text(SizeConversion.formatted(cm: best.sizeCm, unit: sizeUnit))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.text)
                    }
                    .phoneListRow()
                }
            }
        } header: {
            Text("サイズ記録").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 潮汐データの出典（フェーズB-2）

    /// 気象庁データの出典表記（§4.1: 分析タブ末尾に置く）。
    /// 履歴詳細カルテ側の表記とは画面が別なので、ここが分析タブ側の正表記。
    private var tideAttributionSection: some View {
        Section {
            Text("潮汐データ: 気象庁のデータを使用")
                .font(.system(size: 11))
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
        }
    }
}

import SwiftUI
import FishingCore

/// ホームタブ（玄関）。
///
/// - 釣行中は Watch と同じ現在状況のミラー（現在魚種の数・総数・上限進捗）
/// - 最近の釣行を数件
/// - 今月のまとめ（基本集計）
struct HomeView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let startupError = model.startupError {
                    Text("ストアを開けなかったため、記録は保存されません（\(startupError)）")
                        .font(.system(size: 12))
                        .foregroundStyle(PhonePalette.danger)
                        .phoneCard()
                }

                mirrorCard

                recentCard

                monthCard
            }
            .padding(12)
        }
        .background(PhonePalette.bg)
        .navigationTitle("ホーム")
        .navigationDestination(for: UUID.self) { tripID in
            TripDetailView(tripID: tripID)
        }
        .onAppear { model.reload() }
        .task {
            // 釣行中ミラーを保つため、表示中は定期的に読み直す
            // （同期で届いた Watch 側の +1 をここへ反映する）。
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { break }
                model.reload()
            }
        }
    }

    // MARK: - 進行中の釣行ミラー

    @ViewBuilder
    private var mirrorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("進行中の釣行")
                .font(PhoneType.cardTitle)
                .tracking(PhoneType.cardTitleTracking)
                .foregroundStyle(PhonePalette.text)

            if let trip = model.activeTrip {
                activeMirror(trip)
            } else {
                Text("いまは釣行していません。\nWatch側で釣行を開始すると、ここに表示されます。")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
            }
        }
        .phoneCard()
    }

    @ViewBuilder
    private func activeMirror(_ trip: Trip) -> some View {
        let currentID = model.currentSpeciesByTrip[trip.id] ?? trip.currentSpeciesID
        let currentCount = currentID.map { CatchStats.count(model.hits(for: trip.id), forSpecies: $0) } ?? 0

        HStack(spacing: 6) {
            Circle()
                .fill(PhonePalette.action)
                .frame(width: 8, height: 8)
            Text("釣行中")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(PhonePalette.action)
            Spacer()
            Text("\(TripDateText.monthDay(trip.startedAt, timeZoneID: trip.timeZoneID)) \(TripDateText.time(trip.startedAt, timeZoneID: trip.timeZoneID)) 開始")
                .font(.system(size: 11))
                .foregroundStyle(PhonePalette.textSub)
        }

        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.name(for: currentID))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PhonePalette.accent)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(currentCount)")
                        .font(PhoneType.heroNumber)
                        .tracking(PhoneType.heroNumberTracking)
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.text)
                    Text("匹")
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("合計 \(model.totalCount(for: trip)) 匹")
                    .font(PhoneType.totalNumber)
                    .tracking(PhoneType.totalNumberTracking)
                    .monospacedDigit()
                    .foregroundStyle(PhonePalette.text)
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    Text("経過 \(TripDateText.elapsed(from: trip.startedAt, to: context.date))")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                }
                if let placeName = model.placeName(for: trip) {
                    Text(placeName)
                        .font(.system(size: 12))
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
        }

        if trip.keepLimit != nil {
            limitProgress(trip)
        }

        let rows = model.breakdown(for: trip)
        if rows.count > 1 {
            Divider().overlay(PhonePalette.border)
            ForEach(rows, id: \.speciesID) { row in
                HStack {
                    Text(row.name)
                        .font(.system(size: 13))
                        .foregroundStyle(row.speciesID == currentID ? PhonePalette.accent : PhonePalette.text)
                    Spacer()
                    Text("\(row.count) 匹")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
        }
    }

    @ViewBuilder
    private func limitProgress(_ trip: Trip) -> some View {
        let status = model.limitStatus(for: trip)
        let color: Color = switch status {
        case .reached: PhonePalette.danger
        case .approaching: PhonePalette.warn
        default: PhonePalette.action
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("キープ \(model.keptCount(for: trip)) / \(trip.keepLimit ?? 0) 匹")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(PhonePalette.textSub)
                Spacer()
                if status == .reached {
                    Text("上限に到達")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PhonePalette.danger)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(PhonePalette.surfaceRaised)
                    Rectangle()
                        .fill(color)
                        .frame(width: geo.size.width * model.limitProgress(for: trip))
                }
            }
            .frame(height: 8)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    // MARK: - 最近の釣行

    @ViewBuilder
    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最近の釣行")
                .font(PhoneType.cardTitle)
                .tracking(PhoneType.cardTitleTracking)
                .foregroundStyle(PhonePalette.text)

            let recent = Array(model.finishedTrips.prefix(3))
            if recent.isEmpty {
                Text("まだ記録がありません。")
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
            } else {
                ForEach(recent, id: \.id) { trip in
                    NavigationLink(value: trip.id) {
                        // カード内（List の外）では標準シェブロンが出ない
                        // ため、自前シェブロンを表示する（項目23）。
                        TripRowView(trip: trip, showsChevron: true)
                    }
                    .buttonStyle(.plain)
                    if trip.id != recent.last?.id {
                        Divider().overlay(PhonePalette.border)
                    }
                }
            }
        }
        .phoneCard()
    }

    // MARK: - 今月のまとめ

    @ViewBuilder
    private var monthCard: some View {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        let monthTrips = model.finishedTrips.filter { trip in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: trip.timeZoneID) ?? .current
            let tripComps = calendar.dateComponents([.year, .month], from: trip.startedAt)
            return tripComps.year == comps.year && tripComps.month == comps.month
        }
        let monthHits = monthTrips.flatMap { model.validHits(for: $0.id) }
        let summary = TripAnalytics.summary(trips: monthTrips, hits: monthHits)

        VStack(alignment: .leading, spacing: 8) {
            Text("今月のまとめ")
                .font(PhoneType.cardTitle)
                .tracking(PhoneType.cardTitleTracking)
                .foregroundStyle(PhonePalette.text)

            summaryRow("釣行回数", "\(summary.tripCount) 回")
            summaryRow("総匹数", "\(summary.totalCount) 匹")
            if let top = TripAnalytics.speciesBreakdown(hits: monthHits).first {
                summaryRow("一番釣れた魚種", "\(model.name(for: top.speciesID))（\(top.count) 匹）")
            }
        }
        .phoneCard()
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(PhonePalette.textSub)
            Spacer()
            Text(value)
                .font(PhoneType.barValue)
                .monospacedDigit()
                .foregroundStyle(PhonePalette.text)
        }
    }
}

/// 履歴一覧と共通の釣行行（日付・場所・総匹数・魚種（匹数順に最大3種＋ほか））。
///
/// シェブロンは表示側で一本化する（実機フィードバック項目23: 履歴一覧で
/// 「>>」になる重複の解消）。履歴タブは List 内の NavigationLink が標準
/// シェブロンを出すため `showsChevron = false`（既定）にし、ホームの
/// 「最近の釣行」は List の外（カード内）で標準シェブロンが出ないため、
/// 呼び出し側が `true` を渡して自前シェブロンだけを出す。
struct TripRowView: View {
    @Environment(PhoneModel.self) private var model
    let trip: Trip
    var showsChevron: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(TripDateText.day(trip.startedAt, timeZoneID: trip.timeZoneID))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(PhonePalette.text)
                    Text(trip.kind.phoneLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(PhonePalette.textSub)
                    if trip.state == .active {
                        Text("釣行中")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(PhonePalette.action)
                    }
                }
                Text(model.placeName(for: trip) ?? "場所未設定")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.textSub)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(model.totalCount(for: trip))")
                        .font(PhoneType.rowNumber)
                        .tracking(PhoneType.rowNumberTracking)
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.text)
                    Text("匹")
                        .font(.system(size: 11))
                        .foregroundStyle(PhonePalette.textSub)
                }
                if let summary = model.speciesSummary(for: trip) {
                    Text(summary)
                        .font(.system(size: 11))
                        .foregroundStyle(PhonePalette.textSub)
                        .lineLimit(1)
                }
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PhonePalette.textSub)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

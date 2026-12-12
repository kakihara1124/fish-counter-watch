import SwiftUI
import Charts
import MapKit
import FishingCore

/// 釣行詳細。履歴の本体であり、事後修正の場所（要件の決定事項）。
///
/// できること: ヒットの追加・削除、魚種の付け替え、サイズ入力（単位設定に従う）、
/// キープ／リリース切替、場所の後付け（既存選択・新規作成・未設定に戻す）、
/// メモ編集、釣行種別の変更、釣行の削除（ページ内2段階確認）。
struct TripDetailView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PhoneSettingsKey.sizeUnit) private var sizeUnit: SizeUnit = .centimeter

    let tripID: UUID

    @State private var memoText = ""
    @State private var memoInitialized = false
    @State private var placeMode: PlaceMode = .current
    @State private var newPlaceName = ""
    @State private var showAddHit = false
    @State private var addHitSpeciesID: UUID?
    @State private var addHitDate = Date()
    @State private var addHitKept = true
    @State private var pendingDeleteHitID: UUID?
    @State private var sizeEditHitID: UUID?
    @State private var confirmDeleteTrip = false
    // 共有は「作成→行が増える」2段階だと、押しても何も起きないように
    // 見える（2026-12-12 実機フィードバック）。1ボタンで画像化して
    // そのまま共有シートを開き、失敗時はメッセージを出す。
    @State private var sharePayload: ShareImagePayload?
    @State private var shareFailed = false

    // 釣行カルテ（潮汐グラフ）の読み込み状態（2026-12-11 項目2）。
    private enum TideLoadState: Equatable {
        case idle
        case loading
        case loaded
        case unavailable(String)
    }

    /// 開始日から釣行の終了日までの各日分（表示範囲は釣行の実期間。
    /// 途中日の取得に失敗した場合は、取得できた範囲までで表示する）。
    @State private var tideDays: [TideDay] = []
    @State private var tideStationName: String?
    @State private var tideLoadState: TideLoadState = .idle

    private enum PlaceMode: Hashable {
        case current
        case new
    }

    private var trip: Trip? { model.trip(id: tripID) }

    var body: some View {
        Group {
            if let trip {
                detailList(trip)
            } else {
                ContentUnavailableView(
                    "釣行が見つかりません",
                    systemImage: "exclamationmark.triangle",
                    description: Text("この釣行は削除された可能性があります。")
                )
            }
        }
        .background(PhonePalette.bg)
        .navigationTitle("釣行詳細")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { initializeStates() }
        .task(id: "\(tripID.uuidString)-\(model.entitlement.plan)") {
            await loadTideIfNeeded()
        }
        .sheet(isPresented: sizeEditPresented) {
            if let hitID = sizeEditHitID,
               let hit = model.validHits(for: tripID).first(where: { $0.id == hitID }) {
                SizeEditView(hit: hit)
            }
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: [payload.image])
        }
    }

    private var sizeEditPresented: Binding<Bool> {
        Binding(
            get: { sizeEditHitID != nil },
            set: { if !$0 { sizeEditHitID = nil } }
        )
    }

    // MARK: - 本体

    private func detailList(_ trip: Trip) -> some View {
        // リズム集計はカルテ（ラッシュ帯）と「釣行の流れ」の両方で使うため、
        // ここで1回だけ計算して渡す（二重計算の回避。レビュー中-4 対応）。
        let detailHits = model.validHits(for: trip.id)
        let rhythm = TripRhythmAnalytics.rhythm(trip: trip, hits: detailHits)
        return List {
            summarySection(trip)
            shareSection(trip)
            placeSection(trip)
            hitsSection(trip)
            tideSection(trip, rhythm: rhythm)
            rhythmSection(trip, rhythm: rhythm, hits: detailHits)
            memoSection(trip)
            deleteSection(trip)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - 概要

    private func summarySection(_ trip: Trip) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(TripDateText.day(trip.startedAt, timeZoneID: trip.timeZoneID))
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(model.totalCount(for: trip))")
                        .font(PhoneType.heroNumber)
                        .tracking(PhoneType.heroNumberTracking)
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.text)
                    Text("匹")
                        .font(.system(size: 14))
                        .foregroundStyle(PhonePalette.textSub)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("キープ \(model.keptCount(for: trip)) 匹")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                        Text("リリース \(model.releasedCount(for: trip)) 匹")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
                ForEach(model.breakdown(for: trip), id: \.speciesID) { row in
                    HStack {
                        Text(row.name)
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.text)
                        Spacer()
                        Text("\(row.count) 匹")
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
                Divider().overlay(PhonePalette.border)
                HStack {
                    Text(trip.state == .active ? "開始" : "時間")
                        .font(.system(size: 12))
                        .foregroundStyle(PhonePalette.textSub)
                    Spacer()
                    Text(timeRangeText(trip))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                }
                if let limit = trip.keepLimit {
                    HStack {
                        Text("キープ上限")
                            .font(.system(size: 12))
                            .foregroundStyle(PhonePalette.textSub)
                        Spacer()
                        Text("\(model.keptCount(for: trip)) / \(limit) 匹")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
            }
            .phoneListRow()

            Picker("種別", selection: kindBinding(trip)) {
                ForEach(TripKind.allCases, id: \.self) { kind in
                    Text(kind.phoneLabel).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .phoneListRow()

            Picker("フィールド", selection: fieldBinding(trip)) {
                Text("未設定").tag(UUID?.none)
                // 現在割り当たっているフィールドが論理削除済みで候補に無い
                // 場合は、そのフィールド自体を選択肢に含めて実態どおり
                // 表示する（含めないとタグ不一致で「未設定」に見える）。
                if let fieldID = trip.fieldID,
                   !model.fields.contains(where: { $0.id == fieldID }),
                   let name = model.fieldName(for: trip) {
                    Text(name).tag(UUID?.some(fieldID))
                }
                ForEach(model.fields, id: \.id) { field in
                    Text(field.name).tag(UUID?.some(field.id))
                }
            }
            .phoneListRow()

            if trip.state == .active {
                Button("釣行を終了する") {
                    model.finishTrip(trip.id)
                }
                .foregroundStyle(PhonePalette.accent)
                .phoneListRow()
            }
        }
    }

    // MARK: - 釣果の共有（S5）

    /// 共有レポートのプレビューと、画像化しての共有導線。
    /// 載せる内容は FishingCore の `ShareReportData` が決める
    /// （日付・場所名・総数・魚種別内訳のみ。座標・予測表現は入れない）。
    private func shareSection(_ trip: Trip) -> some View {
        let report = ShareReportData.make(
            trip: trip,
            hits: model.hits(for: trip.id),
            speciesName: { model.name(for: $0) },
            placeName: model.placeName(for: trip)
        )
        return Section {
            ShareReportCard(report: report)
                .phoneListRow()

            Button("レポート画像を共有") {
                let renderer = ImageRenderer(
                    content: ShareReportCard(report: report).frame(width: 340)
                )
                renderer.scale = 3
                if let image = renderer.uiImage {
                    shareFailed = false
                    sharePayload = ShareImagePayload(image: image)
                } else {
                    // 無反応に見える経路を作らない: 失敗は必ず表示する。
                    shareFailed = true
                }
            }
            .foregroundStyle(PhonePalette.accent)
            .phoneListRow()

            if shareFailed {
                Text("レポート画像を作成できませんでした。もう一度お試しください。")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.danger)
                    .phoneListRow()
            }
        } header: {
            Text("釣果の共有").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    private func timeRangeText(_ trip: Trip) -> String {
        let start = TripDateText.time(trip.startedAt, timeZoneID: trip.timeZoneID)
        if let endedAt = trip.endedAt {
            let end = TripDateText.time(endedAt, timeZoneID: trip.timeZoneID)
            return "\(start)〜\(end)（\(TripDateText.duration(from: trip.startedAt, to: endedAt))）"
        }
        return "\(start)〜（進行中）"
    }

    private func kindBinding(_ trip: Trip) -> Binding<TripKind> {
        Binding(
            get: { trip.kind },
            set: { model.updateKind(tripID: trip.id, kind: $0) }
        )
    }

    private func fieldBinding(_ trip: Trip) -> Binding<UUID?> {
        Binding(
            get: { trip.fieldID },
            set: { model.assignField(tripID: trip.id, fieldID: $0) }
        )
    }

    // MARK: - 場所（後付け。M7b）

    private func placeSection(_ trip: Trip) -> some View {
        Section {
            Picker("場所", selection: placeBinding(trip)) {
                Text("未設定").tag(UUID?.none)
                ForEach(model.places, id: \.id) { place in
                    Text(place.name).tag(UUID?.some(place.id))
                }
            }
            .phoneListRow()

            Picker("追加方法", selection: $placeMode) {
                Text("一覧から選ぶ").tag(PlaceMode.current)
                Text("新規入力").tag(PlaceMode.new)
            }
            .pickerStyle(.segmented)
            .phoneListRow()

            if placeMode == .new {
                HStack {
                    TextField("新しい場所名", text: $newPlaceName)
                    Button("作成して設定") {
                        model.createPlaceAndAssign(tripID: trip.id, name: newPlaceName)
                        newPlaceName = ""
                        placeMode = .current
                    }
                    .disabled(newPlaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .foregroundStyle(PhonePalette.accent)
                }
                .phoneListRow()
            }

            if let latitude = trip.latitude, let longitude = trip.longitude {
                // 開始地点の地図（2026-12-11 実機フィードバック項目3）。
                // Apple Map に開始地点のピンを出す。座標はこの端末内の
                // 表示にのみ使い、共有画像・CSV には含めない（従来原則）。
                // リストのスクロールと競合しないよう操作は無効化する。
                let coordinate = CLLocationCoordinate2D(
                    latitude: latitude, longitude: longitude)
                Map(initialPosition: .region(MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                ))) {
                    Marker("開始地点", coordinate: coordinate)
                }
                .mapControlVisibility(.hidden)
                .allowsHitTesting(false)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(PhonePalette.surface)
                .listRowSeparator(.hidden)

                Text("GPS記録あり（開始時の座標は端末内のみに保存されています）")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            } else {
                // 座標が無い釣行は地図を出さず、理由を正直に説明する
                // （開始時に位置を取得できなかった場合に座標が残らない）。
                Text("GPS記録なし")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PhonePalette.text)
                    .phoneListRow()
                Text("この釣行では開始時に位置情報を取得できなかったため、地図は表示されません。Watch の位置情報の許可設定や、そのときの受信状況によって記録できないことがあります。")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
        } header: {
            Text("場所").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    private func placeBinding(_ trip: Trip) -> Binding<UUID?> {
        Binding(
            get: { trip.placeID },
            set: { model.assignPlace(tripID: trip.id, placeID: $0) }
        )
    }

    // MARK: - ヒット記録

    private func hitsSection(_ trip: Trip) -> some View {
        let hits = model.validHits(for: trip.id)
        return Section {
            ForEach(hits, id: \.id) { hit in
                hitRow(trip: trip, hit: hit)
            }

            Button {
                prepareAddHit(trip)
                showAddHit = true
            } label: {
                HStack {
                    Image(systemName: "plus.circle")
                    Text("ヒットを追加")
                }
                .foregroundStyle(PhonePalette.accent)
            }
            .phoneListRow()

            if showAddHit {
                addHitForm(trip)
            }
        } header: {
            Text("ヒット記録（\(hits.count) 件）").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    @ViewBuilder
    private func hitRow(trip: Trip, hit: Hit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(TripDateText.time(hit.caughtAt, timeZoneID: hit.timeZoneID))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(PhonePalette.text)

                // 魚種の付け替え
                Menu {
                    ForEach(model.orderedCandidates(mode: .frequency), id: \.id) { species in
                        Button(species.name) {
                            model.setHitSpecies(hit.id, speciesID: species.id)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(model.name(for: hit.speciesID))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PhonePalette.accent)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }

                if hit.origin == .manual {
                    Text("手動")
                        .font(.system(size: 10))
                        .foregroundStyle(PhonePalette.textSub)
                }

                Spacer()

                if FeatureGate.canRecordSize(plan: model.entitlement.plan) {
                    Button {
                        sizeEditHitID = hit.id
                    } label: {
                        Text(hit.sizeCm.map { SizeConversion.formatted(cm: $0, unit: sizeUnit) } ?? "サイズ")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(hit.sizeCm == nil ? PhonePalette.textSub : PhonePalette.text)
                    }
                    .buttonStyle(.plain)
                } else {
                    // サイズ記録はプロのみ。フリー／スタンダードではロック表示にし、
                    // 記録済みの値があればそれだけは見せる（要件のゲーティングUI）。
                    HStack(spacing: 3) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                        Text(hit.sizeCm.map { SizeConversion.formatted(cm: $0, unit: sizeUnit) } ?? "サイズ")
                            .font(.system(size: 12))
                            .monospacedDigit()
                    }
                    .foregroundStyle(PhonePalette.textSub)
                }

                Button {
                    model.setHitKept(hit.id, isKept: !hit.isKept)
                } label: {
                    Text(hit.isKept ? "キープ" : "リリース")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(hit.isKept ? PhonePalette.action : PhonePalette.warn)
                }
                .buttonStyle(.plain)

                Button {
                    pendingDeleteHitID = (pendingDeleteHitID == hit.id) ? nil : hit.id
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.danger)
                }
                .buttonStyle(.plain)
            }

            if pendingDeleteHitID == hit.id {
                HStack(spacing: 12) {
                    Button("このヒットを削除する") {
                        model.deleteHit(hit.id)
                        pendingDeleteHitID = nil
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PhonePalette.danger)
                    Button("キャンセル") {
                        pendingDeleteHitID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                }
            }
        }
        .phoneListRow()
    }

    @ViewBuilder
    private func addHitForm(_ trip: Trip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("魚種", selection: $addHitSpeciesID) {
                Text("選択してください").tag(UUID?.none)
                ForEach(model.orderedCandidates(mode: .frequency), id: \.id) { species in
                    Text(species.name).tag(UUID?.some(species.id))
                }
            }
            DatePicker("時刻", selection: $addHitDate, displayedComponents: [.date, .hourAndMinute])
            Toggle("キープ", isOn: $addHitKept)
                .tint(PhonePalette.action)
            HStack {
                Button("追加する") {
                    guard let speciesID = addHitSpeciesID else { return }
                    model.addManualHit(
                        tripID: trip.id, speciesID: speciesID,
                        caughtAt: addHitDate, isKept: addHitKept
                    )
                    showAddHit = false
                }
                .disabled(addHitSpeciesID == nil)
                .foregroundStyle(PhonePalette.accent)
                Spacer()
                Button("閉じる") { showAddHit = false }
                    .foregroundStyle(PhonePalette.textSub)
            }
        }
        .phoneListRow()
    }

    private func prepareAddHit(_ trip: Trip) {
        if addHitSpeciesID == nil {
            addHitSpeciesID = model.currentSpeciesByTrip[trip.id]
                ?? trip.currentSpeciesID
                ?? model.orderedCandidates(mode: .frequency).first?.id
        }
        addHitDate = trip.endedAt ?? Date()
        addHitKept = true
    }

    // MARK: - 釣行カルテ（潮汐グラフ。2026-12-11 項目2でフェーズB-2から前倒し）

    private func tideSection(
        _ trip: Trip, rhythm: TripRhythmAnalytics.TripRhythm
    ) -> some View {
        Section {
            if !FeatureGate.canUseAnalysis(plan: model.entitlement.plan) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text("潮汐グラフはプロで利用できます")
                        .font(.system(size: 14))
                }
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
            } else {
                switch tideLoadState {
                case .idle, .loading:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("潮データを取得中…")
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.textSub)
                    }
                    .phoneListRow()
                case .unavailable(let message):
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                        .phoneListRow()
                case .loaded:
                    if let firstDay = tideDays.first {
                        tideCarte(trip, day: firstDay, days: tideDays, rhythm: rhythm)
                    }
                }
            }
        } header: {
            Text("潮汐グラフ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    /// 潮位カーブ（気象庁の毎時潮位＝実データ）に満干潮の線とヒット時刻を重ねる。
    /// ヒット点の高さは毎時潮位の線形補間（表示上の近似。保存はしない。§4.4）。
    ///
    /// 表示範囲は開始日から釣行の終了日まで（`loadTideIfNeeded` が実期間に
    /// 合わせて読み込む）。日跨ぎでない釣行は開始日の24時間だけになる。
    /// ヒットは全期間分をプロットする。補間はヒットが属する日の毎時潮位を
    /// 使い、23時台は翌日データがあれば翌日0時の潮位へ向けて補間する。
    private func tideCarte(
        _ trip: Trip, day: TideDay, days: [TideDay],
        rhythm: TripRhythmAnalytics.TripRhythm
    ) -> some View {
        let dayStart = Self.dayStart(year: day.year, month: day.month, day: day.day)
        let rangeEnd = dayStart.addingTimeInterval(Double(days.count) * 24 * 3600)
        // 日ごとの開始時刻と毎時潮位点列（補間の所属日判定にも使う）。
        let daySlices: [(start: Date, day: TideDay, points: [(time: Date, level: Int)])] =
            days.enumerated().map { index, tideDayItem in
                let start = dayStart.addingTimeInterval(Double(index) * 24 * 3600)
                let points = tideDayItem.hourlyLevelsCm.enumerated().map {
                    (time: start.addingTimeInterval(Double($0.offset) * 3600),
                     level: $0.element)
                }
                return (start: start, day: tideDayItem, points: points)
            }
        let hourly = daySlices.flatMap(\.points)
        let allEvents = days.flatMap(\.events).sorted { $0.time < $1.time }
        // 注: [Hit].filter の末尾クロージャは SwiftData の Predicate 版
        // オーバーロードに解決されてしまうため、明示ループで絞り込む。
        var hits: [Hit] = []
        for hit in model.validHits(for: trip.id)
        where hit.caughtAt >= dayStart && hit.caughtAt < rangeEnd {
            hits.append(hit)
        }
        // ヒット点の高さは、ヒットが属する日の毎時潮位で補間する。
        // 23時台の補間は、翌日分が読み込めていれば翌日0時の潮位を使う
        // （無い場合は従来どおり当日23時の値で平らになる）。
        func hitLevel(_ hit: Hit) -> Double {
            let sliceIndex = daySlices.lastIndex { hit.caughtAt >= $0.start } ?? 0
            let slice = daySlices[sliceIndex]
            let nextDayFirstLevel = sliceIndex + 1 < daySlices.count
                ? daySlices[sliceIndex + 1].day.hourlyLevelsCm.first
                : nil
            return Self.interpolatedLevel(
                at: hit.caughtAt, hourlyLevelsCm: slice.day.hourlyLevelsCm,
                dayStart: slice.start, nextDayFirstLevelCm: nextDayFirstLevel)
        }
        // ラッシュ区間はグラフの背景に帯で重ねる（カルテの磨き込み。
        // リズム集計は detailList で1回だけ計算したものを渡してもらう）。
        return Group {
            Chart {
                ForEach(Array(rhythm.rushes.enumerated()), id: \.offset) { _, rush in
                    RectangleMark(
                        xStart: .value("ラッシュ開始", rush.startedAt),
                        xEnd: .value("ラッシュ終了", rush.endedAt)
                    )
                    .foregroundStyle(PhonePalette.action.opacity(0.13))
                }
                ForEach(hourly, id: \.time) { point in
                    AreaMark(
                        x: .value("時刻", point.time),
                        y: .value("潮位", point.level)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(PhonePalette.tide.opacity(0.18))
                }
                ForEach(hourly, id: \.time) { point in
                    LineMark(
                        x: .value("時刻", point.time),
                        y: .value("潮位", point.level)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(PhonePalette.tide)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                }
                ForEach(allEvents, id: \.time) { event in
                    RuleMark(x: .value("満干潮", event.time))
                        .foregroundStyle(PhonePalette.textSub.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .center) {
                            Text(event.kind == .high ? "満潮" : "干潮")
                                .font(.system(size: 9))
                                .foregroundStyle(PhonePalette.textSub)
                        }
                }
                // ヒットは縁取りのある二重丸（外側=地色の大きい丸、内側=warn 色）。
                ForEach(hits, id: \.id) { hit in
                    PointMark(
                        x: .value("ヒット", hit.caughtAt),
                        y: .value("潮位", hitLevel(hit))
                    )
                    .foregroundStyle(PhonePalette.surface)
                    .symbolSize(130)
                }
                ForEach(hits, id: \.id) { hit in
                    PointMark(
                        x: .value("ヒット", hit.caughtAt),
                        y: .value("潮位", hitLevel(hit))
                    )
                    .foregroundStyle(PhonePalette.warn)
                    .symbolSize(55)
                }
            }
            .chartXScale(domain: dayStart...rangeEnd)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                        .foregroundStyle(PhonePalette.border.opacity(0.5))
                    AxisValueLabel {
                        if let level = value.as(Int.self) {
                            Text("\(level) cm")
                                .font(.system(size: 10))
                                .foregroundStyle(PhonePalette.textSub)
                        }
                    }
                }
            }
            .frame(height: 190)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(PhonePalette.surface)
            .listRowSeparator(.hidden)

            ForEach(allEvents, id: \.time) { event in
                HStack {
                    Text(event.kind == .high ? "満潮" : "干潮")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PhonePalette.text)
                    if let offsetLabel = Self.dayOffsetLabel(for: event.time, dayStart: dayStart) {
                        Text(offsetLabel)
                            .font(.system(size: 11))
                            .foregroundStyle(PhonePalette.textSub)
                    }
                    Spacer()
                    Text(Self.timeText(event.time))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.text)
                    Text("\(event.levelCm) cm")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                }
                .phoneListRow()
            }

            if let tideNameText = Self.tideNameText(days: days) {
                Text("潮まわり: \(tideNameText)")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
            Text(rhythm.rushes.isEmpty
                ? "● ヒット時刻"
                : "● ヒット時刻　■ ラッシュ区間")
                .font(.system(size: 11))
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
            Text("\(tideStationName ?? day.stationID) の潮位表（気象庁のデータを使用）")
                .font(.system(size: 11))
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
        }
    }

    /// イベントが開始日から何日後かを示すラベル（開始日当日は nil）。
    /// 2日目までは「翌日」、3日目以降は「N日後」。
    private static func dayOffsetLabel(for date: Date, dayStart: Date) -> String? {
        let offset = Int(date.timeIntervalSince(dayStart) / (24 * 3600))
        switch offset {
        case ...0:
            return nil
        case 1:
            return "翌日"
        default:
            return "\(offset)日後"
        }
    }

    /// 潮まわり表示（開始日分を正とし、期間中に異なる潮まわりがあれば
    /// 最初に異なる日分だけを併記する）。
    private static func tideNameText(days: [TideDay]) -> String? {
        guard let first = days.first, let name = first.tideName else {
            return days.dropFirst().first?.tideName
        }
        for (offset, day) in days.enumerated().dropFirst() {
            if let other = day.tideName, other != name {
                let label = offset == 1 ? "翌日" : "\(offset)日後"
                return "\(name)（\(label): \(other)）"
            }
        }
        return name
    }

    /// 観測局の決定（スナップショット→GPS最寄り→前回使用の順。§4.2）と
    /// TideDay の取得。取得できたらスナップショットを Trip に保存して使い回す。
    private func loadTideIfNeeded() async {
        guard tideLoadState == .idle else { return }
        guard FeatureGate.canUseAnalysis(plan: model.entitlement.plan) else { return }
        guard let trip else { return }
        tideLoadState = .loading

        var stationID = trip.tideSnapshot?.stationID
        if stationID == nil, let latitude = trip.latitude, let longitude = trip.longitude {
            stationID = TideStations.nearest(latitude: latitude, longitude: longitude)?.id
        }
        if stationID == nil {
            stationID = UserDefaults.standard.string(forKey: TideService.lastStationDefaultsKey)
        }
        guard let stationID, let station = TideStations.station(id: stationID) else {
            tideLoadState = .unavailable("潮データがありません（位置情報がないため観測局を特定できません）")
            return
        }
        tideStationName = station.name

        guard let day = await TideService.tideDay(stationID: stationID, on: trip.startedAt) else {
            tideLoadState = .unavailable("潮データを取得できませんでした（通信環境をご確認ください）")
            return
        }
        // 「前回使用の観測局」は取得に成功した地点だけを残す（レビュー 小）。
        UserDefaults.standard.set(stationID, forKey: TideService.lastStationDefaultsKey)
        // 表示範囲は釣行の実期間: 開始日〜終了日。終了日は endedAt、
        // 無ければ最終ヒット時刻、それも無ければ開始日（＝24時間表示）。
        // 日単位で順に読み、途中日の取得に失敗したら取得できた範囲で
        // 表示する（範囲外のヒットはグラフから外れるが、黙って48時間に
        // 広げるより実期間に忠実な方を取る）。スナップショットの後追い
        // 保存は従来どおり開始日分のみ。
        let startDayStart = Self.dayStart(year: day.year, month: day.month, day: day.day)
        let lastHitAt = model.validHits(for: trip.id).map(\.caughtAt).max()
        let endDate = trip.endedAt ?? lastHitAt ?? trip.startedAt
        let endDayStart = Self.dayStart(of: endDate)
        let dayCount = max(
            1,
            Int(endDayStart.timeIntervalSince(startDayStart) / (24 * 3600)) + 1)
        var days: [TideDay] = [day]
        for offset in 1..<dayCount {
            let date = startDayStart.addingTimeInterval(Double(offset) * 24 * 3600)
            guard let nextDay = await TideService.tideDay(stationID: stationID, on: date) else {
                break
            }
            days.append(nextDay)
        }
        tideDays = days
        // スナップショットが無い場合に加え、地点未設定・潮位レベルなしの
        // 旧形式の場合も後追いで埋める（§4.3。レビュー 小）。
        if trip.tideSnapshot?.stationID == nil || trip.tideSnapshot?.highTide1LevelCm == nil {
            model.saveTideSnapshot(tripID: trip.id, snapshot: day.tideSnapshot())
        }
        tideLoadState = .loaded
    }

    private static func dayStart(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .asiaTokyo
        return calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date()
    }

    /// 指定日時の属する日（JST）の開始時刻。
    private static func dayStart(of date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .asiaTokyo
        return calendar.startOfDay(for: date)
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = .asiaTokyo
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }

    /// ヒット点の表示高さ（毎時潮位の線形補間。表示専用の近似で、保存しない）。
    ///
    /// 23時台は、翌日分が読み込めていれば翌日0時の潮位へ向けて補間する
    /// （`nextDayFirstLevelCm`）。無い場合は従来どおり23時の値で平らになる。
    private static func interpolatedLevel(
        at date: Date, hourlyLevelsCm: [Int], dayStart: Date,
        nextDayFirstLevelCm: Int? = nil
    ) -> Double {
        guard !hourlyLevelsCm.isEmpty else { return 0 }
        let hour = date.timeIntervalSince(dayStart) / 3600
        guard hour > 0 else { return Double(hourlyLevelsCm[0]) }
        let lower = min(Int(hour.rounded(.down)), hourlyLevelsCm.count - 1)
        let fraction = hour - Double(lower)
        let lowerLevel = Double(hourlyLevelsCm[lower])
        let upperLevel: Double
        if lower + 1 < hourlyLevelsCm.count {
            upperLevel = Double(hourlyLevelsCm[lower + 1])
        } else if let nextDayFirstLevelCm {
            upperLevel = Double(nextDayFirstLevelCm)
        } else {
            upperLevel = lowerLevel
        }
        return lowerLevel + (upperLevel - lowerLevel) * fraction
    }

    // MARK: - 釣行の流れ（ラッシュ区間・沈黙・ペース。プロ分析の追加分）

    /// その釣行のリズム表示。集計は FishingCore の `TripRhythmAnalytics`
    /// （純関数）が担い、ここは表示に徹する。潮データが無くても出るため
    /// 潮汐グラフとは別セクションにし、ゲートは分析と同じプロ条件。
    /// リズム本体は detailList で計算済みのものを受け取る（中-4 対応）。
    private func rhythmSection(
        _ trip: Trip, rhythm: TripRhythmAnalytics.TripRhythm, hits: [Hit]
    ) -> some View {
        Section {
            if !FeatureGate.canUseAnalysis(plan: model.entitlement.plan) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text("釣行の流れはプロで利用できます")
                        .font(.system(size: 14))
                }
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
            } else {
                if hits.isEmpty {
                    Text("ヒットが記録されると表示されます")
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                        .phoneListRow()
                } else {
                    let pace = TripRhythmAnalytics.hourlyPace(trip: trip, hits: hits)
                    let maxPace = pace.map(\.count).max() ?? 0

                    if !rhythm.rushes.isEmpty {
                        Text("ラッシュ区間")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PhonePalette.text)
                            .phoneListRow()
                        ForEach(Array(rhythm.rushes.enumerated()), id: \.offset) { _, rush in
                            HStack(spacing: 8) {
                                Text("\(TripDateText.time(rush.startedAt, timeZoneID: trip.timeZoneID))〜\(TripDateText.time(rush.endedAt, timeZoneID: trip.timeZoneID))")
                                    .font(.system(size: 13))
                                    .monospacedDigit()
                                    .foregroundStyle(PhonePalette.text)
                                Spacer()
                                Text("\(rush.hitCount)匹・\(TripDateText.duration(from: rush.startedAt, to: rush.endedAt))")
                                    .font(.system(size: 13))
                                    .monospacedDigit()
                                    .foregroundStyle(PhonePalette.textSub)
                            }
                            .phoneListRow()
                        }
                    }

                    if let silence = rhythm.longestSilence {
                        HStack(spacing: 8) {
                            Text("最長の沈黙")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(PhonePalette.text)
                            Spacer()
                            Text("\(TripDateText.duration(from: silence.startedAt, to: silence.endedAt))（\(TripDateText.time(silence.startedAt, timeZoneID: trip.timeZoneID))〜\(TripDateText.time(silence.endedAt, timeZoneID: trip.timeZoneID))）")
                                .font(.system(size: 13))
                                .monospacedDigit()
                                .foregroundStyle(PhonePalette.textSub)
                        }
                        .phoneListRow()
                    }

                    Text("ペース")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PhonePalette.text)
                        .phoneListRow()
                    ForEach(pace, id: \.elapsedHour) { bucket in
                        FlatBarRow(
                            label: "開始\(bucket.elapsedHour + 1)時間目",
                            value: bucket.count,
                            maxValue: maxPace,
                            valueText: "\(bucket.count)匹"
                        )
                        .phoneListRow()
                    }
                }
            }
        } header: {
            Text("釣行の流れ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            if FeatureGate.canUseAnalysis(plan: model.entitlement.plan) {
                Text("ラッシュ区間は、間隔15分以内で3匹以上続いた区間です。")
                    .foregroundStyle(PhonePalette.textSub)
            }
        }
    }

    // MARK: - メモ

    private func memoSection(_ trip: Trip) -> some View {
        Section {
            TextEditor(text: $memoText)
                .frame(minHeight: 64)
                .scrollContentBackground(.hidden)
                .phoneListRow()
            if memoText != trip.memo {
                Button("メモを保存") {
                    model.updateMemo(tripID: trip.id, memo: memoText)
                }
                .foregroundStyle(PhonePalette.accent)
                .phoneListRow()
            }
        } header: {
            Text("メモ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 削除（ページ内2段階確認。ダイアログは使わない）

    private func deleteSection(_ trip: Trip) -> some View {
        Section {
            if confirmDeleteTrip {
                Button("本当にこの釣行を削除する") {
                    model.deleteTrip(trip.id)
                    dismiss()
                }
                .fontWeight(.bold)
                .foregroundStyle(PhonePalette.danger)
                .phoneListRow()
                Button("キャンセル") {
                    confirmDeleteTrip = false
                }
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
            } else {
                Button("この釣行を削除") {
                    confirmDeleteTrip = true
                }
                .foregroundStyle(PhonePalette.danger)
                .phoneListRow()
            }
        }
    }

    // MARK: - 初期化

    private func initializeStates() {
        model.reload()
        if !memoInitialized, let trip {
            memoText = trip.memo
            memoInitialized = true
        }
    }
}

/// サイズ編集シート。入力・表示は設定の単位に従い、保存は常に cm。
struct SizeEditView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PhoneSettingsKey.sizeUnit) private var sizeUnit: SizeUnit = .centimeter

    let hit: Hit
    @State private var input = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("サイズ", text: $input)
                            .keyboardType(.decimalPad)
                        Text(sizeUnit.symbol)
                            .foregroundStyle(PhonePalette.textSub)
                    }
                } header: {
                    Text("サイズ（\(sizeUnit.symbol)）")
                        .phoneSectionHeader()
                        .foregroundStyle(PhonePalette.textSub)
                }
                if hit.sizeCm != nil {
                    Section {
                        Button("サイズを消す", role: .destructive) {
                            model.setHitSize(hit.id, sizeCm: nil)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("サイズ入力")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(Double(input) == nil)
                }
            }
            .onAppear {
                if let cm = hit.sizeCm {
                    let value = SizeConversion.displayValue(fromCm: cm, unit: sizeUnit)
                    input = value == value.rounded()
                        ? String(format: "%.0f", value)
                        : String(format: "%.1f", value)
                }
            }
        }
    }

    private func save() {
        guard let value = Double(input) else { return }
        model.setHitSize(hit.id, sizeCm: SizeConversion.cmValue(fromDisplay: value, unit: sizeUnit))
        dismiss()
    }
}

/// 共有シートへ渡す画像（`sheet(item:)` 用）。
struct ShareImagePayload: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 共有シートへ渡すファイル（`sheet(item:)` 用。設定の書き出しで使う）。
struct ShareFilePayload: Identifiable {
    let id = UUID()
    let url: URL
}

/// システム共有シート（UIActivityViewController）の SwiftUI ラッパー。
/// 「押したらその場でシートが開く」ことを保証するために使う
/// （ShareLink の行が後から増える形は、無反応に見えるため使わない）。
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 釣果共有レポートのカード（詳細画面のプレビュー＝そのまま画像化する元）。
///
/// 画像に入るのは `ShareReportData` の項目だけ: 日付、場所名（名前のみ）、
/// 総数、魚種別内訳、キープ／リリース数。GPS 座標は含めない。
struct ShareReportCard: View {
    let report: ShareReportData

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(report.dateText)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PhonePalette.text)
                Spacer()
                if let placeName = report.placeName {
                    Text(placeName)
                        .font(.system(size: 12))
                        .foregroundStyle(PhonePalette.textSub)
                        .lineLimit(1)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(report.totalCount)")
                    .font(.system(size: 48, weight: .black))
                    .monospacedDigit()
                    .foregroundStyle(PhonePalette.text)
                Text("匹")
                    .font(.system(size: 14))
                    .foregroundStyle(PhonePalette.textSub)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("キープ \(report.keptCount) 匹")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                    Text("リリース \(report.releasedCount) 匹")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
            if !report.breakdown.isEmpty {
                Divider().overlay(PhonePalette.border)
                ForEach(Array(report.breakdown.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.name)
                            .font(.system(size: 13))
                            .foregroundStyle(PhonePalette.text)
                        Spacer()
                        Text("\(row.count) 匹")
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
            }
            Text("Fish Counter Watch")
                .font(.system(size: 10))
                .foregroundStyle(PhonePalette.textSub)
        }
        .padding(16)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 8))
    }
}

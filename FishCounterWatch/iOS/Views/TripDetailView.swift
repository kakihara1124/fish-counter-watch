import SwiftUI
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
    @State private var shareImage: UIImage?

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
        .sheet(isPresented: sizeEditPresented) {
            if let hitID = sizeEditHitID,
               let hit = model.validHits(for: tripID).first(where: { $0.id == hitID }) {
                SizeEditView(hit: hit)
            }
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
        List {
            summarySection(trip)
            shareSection(trip)
            placeSection(trip)
            hitsSection(trip)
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
                        .font(.system(size: 44, weight: .black))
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

            Button("レポート画像を作成") {
                let renderer = ImageRenderer(
                    content: ShareReportCard(report: report).frame(width: 340)
                )
                renderer.scale = 3
                shareImage = renderer.uiImage
            }
            .foregroundStyle(PhonePalette.accent)
            .phoneListRow()

            if let shareImage {
                ShareLink(
                    item: Image(uiImage: shareImage),
                    preview: SharePreview("釣果レポート", image: Image(uiImage: shareImage))
                ) {
                    Text("レポート画像を共有")
                }
                .foregroundStyle(PhonePalette.accent)
                .phoneListRow()
            }
        } header: {
            Text("釣果の共有").foregroundStyle(PhonePalette.textSub)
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

            if trip.latitude != nil, trip.longitude != nil {
                Text("GPS記録あり（開始時の座標は端末内のみに保存されています）")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
        } header: {
            Text("場所").foregroundStyle(PhonePalette.textSub)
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
            Text("ヒット記録（\(hits.count) 件）").foregroundStyle(PhonePalette.textSub)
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
            Text("メモ").foregroundStyle(PhonePalette.textSub)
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
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}

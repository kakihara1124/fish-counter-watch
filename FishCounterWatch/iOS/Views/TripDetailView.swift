import SwiftUI
import Charts
import MapKit
import FishingCore

/// 釣行詳細。履歴の本体であり、事後修正の場所（要件の決定事項）。
///
/// できること: ヒットの削除、魚種の付け替え、サイズ入力（単位設定に従う）、
/// キープ／リリース切替、場所の後付け（場所名の直接入力・未設定に戻す）、
/// メモ編集、釣行の削除（ページ内2段階確認）。
/// 釣行種別（kind）はフィールドの付け替えに追随する（項目27で種別
/// セグメントを削除。フィールド側の kind が正）。
/// なお詳細からの「ヒットの追加」は、項目29（追加できない不具合）を受けて
/// 2026-12-14 のユーザー決定で機能自体を削除した。新規ヒットの追加導線は
/// 持たない（手動記録フォームは釣行そのものの作成であり別機能として存続）。
struct TripDetailView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PhoneSettingsKey.sizeUnit) private var sizeUnit: SizeUnit = .centimeter

    let tripID: UUID

    @State private var memoText = ""
    @State private var memoInitialized = false
    @State private var placeNameText = ""
    @State private var placeNameInitialized = false
    /// 場所が設定済みのときに、入力欄ではなく設定済み表示へ切り替える
    /// ための編集フラグ（項目30: 設定できても見た目が変わらず
    /// 「設定できない」と感じられたため、状態を明示する）。
    @State private var editingPlace = false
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
    /// タイドグラフの拡大表示（項目31: グラフをアップで見たい）。
    @State private var showTideZoom = false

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
        .fullScreenCover(isPresented: $showTideZoom) {
            if let trip, !tideDays.isEmpty,
               let data = makeTideChartData(
                   trip: trip, days: tideDays,
                   rhythm: TripRhythmAnalytics.rhythm(
                       trip: trip, hits: model.validHits(for: trip.id))) {
                TideZoomView(
                    data: data,
                    stationName: tideStationName ?? tideDays[0].stationID
                )
            } else {
                // 条件が外れた場合でも閉じられない空カバーにしない
                // （レビュー中-3: フォールバックにも閉じる導線を置く）。
                ZStack {
                    PhonePalette.bg.ignoresSafeArea()
                    VStack(spacing: 16) {
                        Text("グラフを表示できません")
                            .font(.system(size: 14))
                            .foregroundStyle(PhonePalette.textSub)
                        Button("閉じる") { showTideZoom = false }
                            .foregroundStyle(PhonePalette.accent)
                    }
                }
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

    private func fieldBinding(_ trip: Trip) -> Binding<UUID?> {
        Binding(
            get: { trip.fieldID },
            set: { model.assignField(tripID: trip.id, fieldID: $0) }
        )
    }

    // MARK: - 場所（後付け。M7b）

    private func placeSection(_ trip: Trip) -> some View {
        Section {
            // 項目28: 登録済み一覧から選ぶ仕組みは撤去し、場所名の直接入力に
            // 一本化した。同名の場所があれば find-or-create で再利用される。
            // 項目30: 設定済みのときは入力欄のままにせず、設定済みの場所名を
            // 明示する表示へ切り替える。以前は設定しても入力欄の見た目が
            // 変わらず（変化は「未設定に戻す」の出現だけ）、「設定できない」
            // と感じられたため。変更は「変更する」から入力欄に戻す。
            // 項目33: 設定済みの状態からの「変更する／やっぱりやめる」が
            // 分かりにくい、という実機フィードバックへの対応。従来は名前の
            // 行と操作の行が分かれ、編集中の「キャンセル」が入力欄とは別の
            // 行に単独で出ていた（キーボード表示時は見えにくい）。魚種・
            // フィールドマスタの作法に統一し、表示は「名前＋変更する＋
            // 未設定に戻す」を1行に、編集は「入力欄＋保存＋キャンセル」を
            // 1行にまとめる。確定はマスタと同じ「保存」に揃える。
            if trip.placeID != nil, let assignedName = model.placeName(for: trip) {
                if editingPlace {
                    HStack {
                        TextField("場所名", text: $placeNameText)
                            .textFieldStyle(.roundedBorder)
                        Button("保存") {
                            model.createPlaceAndAssign(tripID: trip.id, name: placeNameText)
                            // 保存後は割り当てられた場所の正式名（トリム済み）に
                            // 再同期してから表示状態へ戻る（レビュー小-2）。
                            if let updatedTrip = model.trip(id: trip.id),
                               let savedName = model.placeName(for: updatedTrip) {
                                placeNameText = savedName
                                editingPlace = false
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(placeNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .foregroundStyle(PhonePalette.accent)
                        Button("キャンセル") {
                            // 入力を破棄して元の名前の表示に戻る（やっぱりやめる）。
                            editingPlace = false
                            placeNameText = assignedName
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PhonePalette.textSub)
                    }
                    .phoneListRow()
                } else {
                    HStack {
                        Text(assignedName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PhonePalette.text)
                        Spacer()
                        Button("変更する") {
                            placeNameText = assignedName
                            editingPlace = true
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.accent)
                        .layoutPriority(1)
                        Button("未設定に戻す") {
                            model.assignPlace(tripID: trip.id, placeID: nil)
                            placeNameText = ""
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(PhonePalette.textSub)
                        .layoutPriority(1)
                    }
                    .phoneListRow()
                }
            } else {
                HStack {
                    TextField("場所名（例: 東京湾・タイ船）", text: $placeNameText)
                    Button("設定") {
                        model.createPlaceAndAssign(tripID: trip.id, name: placeNameText)
                        // 設定後は入力欄を割り当てられた場所の正式名（トリム済み）に
                        // 再同期し、前後空白付き入力が欄に残らないようにする（レビュー小-2）。
                        if let updatedTrip = model.trip(id: trip.id),
                           let assignedName = model.placeName(for: updatedTrip) {
                            placeNameText = assignedName
                            editingPlace = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(placeNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .foregroundStyle(PhonePalette.accent)
                }
                .phoneListRow()

                if editingPlace {
                    // 編集中に同期等で placeID や名前解決が崩れ、入力行側へ
                    // 落ちた場合でも「やっぱりやめる」導線を失わないための
                    // 安全網（レビュー中-3）。通常の編集は上の1行レイアウトで
                    // 完結し、ここには来ない。
                    Button("キャンセル") {
                        editingPlace = false
                        if let updatedTrip = model.trip(id: trip.id) {
                            placeNameText = model.placeName(for: updatedTrip) ?? ""
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
                } else if trip.placeID != nil {
                    // placeName が解決できない場合（場所名の読み込み前など）の
                    // フォールバック: 解除導線だけは常に出す。
                    Button("未設定に戻す") {
                        model.assignPlace(tripID: trip.id, placeID: nil)
                        placeNameText = ""
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
                }
            }

            // 地図に出す座標: 開始地点（あれば）＋座標つきヒットのピン
            // （タップごとのGPS記録。2026-12-14）。開始座標が無い釣行でも
            // ヒット座標があれば地図を出す。
            if let center = mapCenterCoordinate(for: trip) {
                // 開始地点の地図（2026-12-11 実機フィードバック項目3）。
                // Apple Map に開始地点とヒットのピンを出す。座標はこの端末内の
                // 表示にのみ使い、共有画像・CSV には含めない（従来原則）。
                // リストのスクロールと競合しないよう操作は無効化する。
                Map(initialPosition: .region(MKCoordinateRegion(
                    center: center,
                    span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                ))) {
                    if let startCoordinate = startCoordinate(for: trip) {
                        Marker("開始地点", coordinate: startCoordinate)
                    }
                    ForEach(Array(hitCoordinates(for: trip).enumerated()), id: \.offset) { _, coordinate in
                        Marker("ヒット", coordinate: coordinate)
                    }
                }
                .mapControlVisibility(.hidden)
                .allowsHitTesting(false)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(PhonePalette.surface)
                .listRowSeparator(.hidden)

                Text("GPS記録あり（座標は端末内のみに保存されています）")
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
                Text("この釣行では開始時に位置情報を取得できなかったため、地図は表示されません。Watch の位置情報の許可設定や、そのときの受信状況によって記録できないことがあります。位置情報が「正確な位置情報」になっていない場合も記録できません（Watch の設定アプリで確認できます）。")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
        } header: {
            Text("場所").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    /// 地図の開始地点座標（釣行開始時の GPS。無ければ nil）。
    private func startCoordinate(for trip: Trip) -> CLLocationCoordinate2D? {
        guard let latitude = trip.latitude, let longitude = trip.longitude
        else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 地図に出すヒットの座標（座標を持つヒットだけ。タップごとのGPS記録）。
    private func hitCoordinates(for trip: Trip) -> [CLLocationCoordinate2D] {
        model.validHits(for: trip.id).compactMap { hit in
            guard let latitude = hit.latitude, let longitude = hit.longitude
            else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    /// 地図の中心: 開始地点を優先し、無ければ最初のヒット座標。
    /// どちらも無ければ nil（地図自体を出さない）。
    private func mapCenterCoordinate(for trip: Trip) -> CLLocationCoordinate2D? {
        startCoordinate(for: trip) ?? hitCoordinates(for: trip).first
    }

    // MARK: - ヒット記録

    private func hitsSection(_ trip: Trip) -> some View {
        let hits = model.validHits(for: trip.id)
        return Section {
            ForEach(hits, id: \.id) { hit in
                hitRow(trip: trip, hit: hit)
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
    /// グラフ描画用のデータ組み立て（インライン表示と拡大表示で共用）。
    private func makeTideChartData(
        trip: Trip, days: [TideDay],
        rhythm: TripRhythmAnalytics.TripRhythm
    ) -> TideChartData? {
        guard let day = days.first else { return nil }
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
        return TideChartData(
            dayStart: dayStart,
            rangeEnd: rangeEnd,
            hourly: hourly,
            events: allEvents,
            hitPoints: hits.map {
                TideChartData.HitPoint(id: $0.id, time: $0.caughtAt, level: hitLevel($0))
            },
            rushes: rhythm.rushes
        )
    }

    private func tideCarte(
        _ trip: Trip, day: TideDay, days: [TideDay],
        rhythm: TripRhythmAnalytics.TripRhythm
    ) -> some View {
        let data = makeTideChartData(trip: trip, days: days, rhythm: rhythm)
        let dayStart = Self.dayStart(year: day.year, month: day.month, day: day.day)
        let allEvents = days.flatMap(\.events).sorted { $0.time < $1.time }
        // ラッシュ区間はグラフの背景に帯で重ねる（カルテの磨き込み。
        // リズム集計は detailList で1回だけ計算したものを渡してもらう）。
        return Group {
            if let data {
                TideChartView(data: data, scrollable: false)
                    .frame(height: 190)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(PhonePalette.surface)
                    .listRowSeparator(.hidden)
                    // 項目31: グラフをタップすると拡大表示（フルスクリーン）。
                    .onTapGesture { showTideZoom = true }
            }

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
            HStack(spacing: 6) {
                Text(rhythm.rushes.isEmpty
                    ? "● ヒット時刻"
                    : "● ヒット時刻　■ ラッシュ区間")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
                Spacer()
                // 拡大の起動はグラフのタップでもできるが、VoiceOver でも
                // 開けるよう明示ボタンも置く（レビュー中-3）。
                Button {
                    showTideZoom = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10))
                        Text("グラフを拡大")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(PhonePalette.accent)
                }
                .buttonStyle(.borderless)
            }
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
        if !placeNameInitialized, let trip {
            placeNameText = model.placeName(for: trip) ?? ""
            placeNameInitialized = true
        }
    }
}

/// タイドグラフの描画データ（インライン表示と拡大表示で共用）。
struct TideChartData {
    struct HitPoint: Identifiable {
        let id: UUID
        let time: Date
        let level: Double
    }

    let dayStart: Date
    let rangeEnd: Date
    let hourly: [(time: Date, level: Int)]
    let events: [TideEvent]
    let hitPoints: [HitPoint]
    let rushes: [TripRhythmAnalytics.RushInterval]

    var rangeLength: TimeInterval { rangeEnd.timeIntervalSince(dayStart) }

    /// 拡大表示での初期表示幅。24時間の釣行なら12時間分（約2倍）、
    /// 日跨ぎなら24時間分を表示し、残りは横スクロールで見る。
    var initialVisibleLength: TimeInterval {
        rangeLength > 24 * 3600 ? 24 * 3600 : 12 * 3600
    }
}

/// タイドグラフ本体（Swift Charts）。詳細のインライン表示と拡大表示で
/// 同じ描画を使う。配色は夜の海パレット（PhonePalette）に従う。
///
/// 拡大表示（scrollable）では横スクロールに加え、ピンチでの拡大・縮小が
/// できる（項目34（項目31の拡大表示への追加要望）2026-12-14）。拡大は時間軸のみが対象で、中心は
/// 表示中ウィンドウの中央。縦軸（潮位）は全体範囲で固定し、拡大・スクロール
/// で目盛りが動かないようにする。ズームの計算とクランプは FishingCore の
/// `TideChartZoom` が担う。ズーム状態は @State のため、拡大表示を閉じて
/// 開き直すと初期表示（範囲の末尾側・既定の表示幅）に戻る。ダブルタップでも
/// 初期表示に戻せる。
///
/// 項目35: ピンチが実機で効かない不具合の修正（2026-12-14）。項目34の
/// 実装は Charts 内蔵スクロール（chartScrollableAxes + chartScrollPosition）
/// を有効にした Chart に MagnifyGesture を外付けしていたが、実機では
/// Charts 内蔵のパン用ジェスチャ処理がタッチ配送で優先され、外付けの
/// MagnifyGesture が開始されなかった（横スクロールだけが効く症状）。
/// XCUITest の合成ピンチは配送経路が異なるためシミュレータでは発火して
/// いた。対策として内蔵スクロールを廃止し、表示ウィンドウ
/// （windowStart + visibleLength）を自前状態で持ち、X 軸は
/// chartXScale(domain:) で駆動する。ジェスチャは chartOverlay で
/// プロット領域に重ねた透明レイヤーが一括で受け、ピンチ＝拡大・縮小、
/// ドラッグ＝パン（自前実装）とする。
struct TideChartView: View {
    let data: TideChartData
    let scrollable: Bool

    /// 拡大表示のズーム状態（表示幅と表示ウィンドウの開始時刻）。
    @State private var visibleLength: TimeInterval
    @State private var windowStart: Date
    /// ピンチ開始時点のウィンドウ（倍率計算の基準。ジェスチャ中だけ保持）。
    @State private var pinchBase: TideChartZoom.Window?
    /// 直前のピンチイベントの倍率（ジェスチャの再開検出に使う）。
    @State private var pinchLastMagnification: Double?
    /// `pinchBase` を取り直した時点の倍率。実効倍率は
    /// 「現在の倍率 ÷ この値」で計算する（項目35レビュー小-1）。
    @State private var pinchBaseMagnification: Double = 1
    /// 直前のピンチイベントの時刻（イベント間隔による再開検出に使う）。
    @State private var pinchLastEventTime: Date?
    /// 直前のドラッグイベントの水平移動量（パン変換はイベント毎の
    /// 差分を現在のウィンドウへ積み上げるため）。
    @State private var panLastTranslationX: CGFloat?

    init(data: TideChartData, scrollable: Bool) {
        self.data = data
        self.scrollable = scrollable
        let initial = TideChartZoom.initialWindow(
            rangeStart: data.dayStart,
            rangeLength: data.rangeLength,
            initialLength: data.initialVisibleLength)
        _visibleLength = State(initialValue: initial.length)
        _windowStart = State(initialValue: initial.start)
    }

    /// 表示ウィンドウの終了時刻。
    private var windowEnd: Date {
        windowStart.addingTimeInterval(visibleLength)
    }

    var body: some View {
        if scrollable {
            chart
                .chartXScale(domain: windowStart...windowEnd)
                .chartYScale(domain: yDomain)
                .chartOverlay { proxy in
                    // 項目35: ジェスチャは Chart 全面に重ねた透明
                    // レイヤーが受ける。Charts 内蔵ジェスチャは無効化
                    // 済み（内蔵スクロール廃止）のため競合しない。
                    // ヒット領域はプロット領域ではなく Chart 全面にする:
                    // ピンチインは二本指が離れた位置から始まるため、
                    // プロット領域だけだと開始タッチが軸ラベル側へ
                    // はみ出してジェスチャが始まらない（screenshots
                    // run 49210732497 の test15 で実証: ピンチアウトは
                    // 効くがピンチインだけ表示幅が変わらなかった）。
                    // パンのポイント→秒変換にはプロット幅を使う。
                    GeometryReader { geometry in
                        let plotFrame = geometry[proxy.plotAreaFrame]
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .frame(
                                width: geometry.size.width,
                                height: geometry.size.height)
                            .position(
                                x: geometry.size.width / 2,
                                y: geometry.size.height / 2)
                            .gesture(
                                SimultaneousGesture(
                                    pinchGesture,
                                    panGesture(plotWidth: plotFrame.width)))
                            .onTapGesture(count: 2) { resetZoom() }
                    }
                }
                // UIテスト（test15）がピンチ／パンの効果を数値で検証
                // できるよう、現在の表示幅と開始位置を読み取れる形で
                // 公開する（項目35）。
                .accessibilityValue(zoomAccessibilityValue)
        } else {
            chart
                .chartXScale(domain: data.dayStart...data.rangeEnd)
        }
    }

    /// アクセシビリティ値（UIテストの数値アサート用）。表示幅（時間）と
    /// 範囲開始からのウィンドウ開始オフセット（時間）を小数1桁で持ち、
    /// 末尾に現在の X 軸目盛り刻み（分）を付ける。
    ///
    /// 目盛りを値に含めるのは、Charts の軸ラベルがアクセシビリティ
    /// 要素として公開されず、UIテストから要素として取得できないため
    /// （項目35再レビュー中-残: 静的テキスト／全要素種別／24時間表記の
    /// 数字ラベルの3方式いずれでも CI で取得できなかった）。
    /// 「目盛りが表示幅に連動して細かくなる」ことの検証は、実際に
    /// チャートへ渡している `axisStride` の値をここで公開して行う。
    /// VoiceOver でも刻みが読み上げられる副次効果がある。
    private var zoomAccessibilityValue: String {
        let lengthHours = visibleLength / 3600
        let startHours = windowStart.timeIntervalSince(data.dayStart) / 3600
        let stride = TideChartZoom.axisStride(visibleLength: visibleLength)
        let strideMinutes = stride.unit == .hour
            ? stride.count * 60 : stride.count
        return String(
            format: "表示幅 %.1f時間 開始 %.1f時間 目盛り %d分",
            lengthHours, startHours, strideMinutes)
    }

    /// 縦軸（潮位 cm）の固定ドメイン。拡大表示でのみ使い、全体の最下限は
    /// 0 を含める（現行表示の見た目を踏襲）。上限は最大潮位に余白を足す。
    private var yDomain: ClosedRange<Double> {
        let levels = data.hourly.map { Double($0.level) }
            + data.hitPoints.map(\.level)
        guard let maxLevel = levels.max() else { return 0...300 }
        let minLevel = levels.min() ?? 0
        let lower = minLevel >= 0 ? 0.0 : minLevel - 10
        return lower...(maxLevel + 20)
    }

    /// ピンチでの拡大・縮小。中心はジェスチャ開始時点の表示中央。
    ///
    /// `pinchBase` は通常 `onEnded` で破棄されるが、ジェスチャが
    /// キャンセルされると残ることがある（レビュー中-3）。その場合、
    /// 次のジェスチャは倍率が 1 付近から再開するのに対し、前回の倍率は
    /// 1 から離れたまま保持されているため、その不連続を検出して
    /// 現在の表示から取り直す（古い基準でのジャンプ防止）。
    ///
    /// 取り直しの際は、その時点の倍率も基準として保持し
    /// （`pinchBaseMagnification`）、実効倍率は「現在の倍率 ÷ 基準倍率」
    /// で計算する。取り直した瞬間は実効倍率が 1 になるため表示は跳ばず、
    /// 倍率 1.05〜1.15 付近でキャンセルされた浅いピンチでも、次回ピンチの
    /// 開始直後に古い基準の幅へ戻るジャンプが起きない
    /// （項目35レビュー小-1）。再開検出には倍率の不連続に加え、
    /// イベント間隔（0.35秒を超える空白は新規ジェスチャとみなす）も使う。
    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let magnification = Double(value.magnification)
                let eventTime = value.time
                let timeGap = pinchLastEventTime.map {
                    eventTime.timeIntervalSince($0)
                } ?? .infinity
                let looksLikeNewGesture = pinchLastMagnification == nil
                    || timeGap > 0.35
                    || (abs(magnification - 1) < 0.05
                        && abs((pinchLastMagnification ?? 1) - 1) > 0.15)
                if pinchBase == nil || looksLikeNewGesture {
                    pinchBase = TideChartZoom.Window(
                        start: windowStart, length: visibleLength)
                    pinchBaseMagnification = magnification
                }
                pinchLastMagnification = magnification
                pinchLastEventTime = eventTime
                guard let base = pinchBase,
                      pinchBaseMagnification > 0 else { return }
                let effectiveMagnification =
                    magnification / pinchBaseMagnification
                guard effectiveMagnification.isFinite,
                      effectiveMagnification > 0 else { return }
                let window = TideChartZoom.pinchedWindow(
                    rangeStart: data.dayStart,
                    rangeLength: data.rangeLength,
                    base: base,
                    magnification: effectiveMagnification,
                    anchor: base.center)
                visibleLength = window.length
                windowStart = window.start
            }
            .onEnded { _ in
                pinchBase = nil
                pinchLastMagnification = nil
                pinchBaseMagnification = 1
                pinchLastEventTime = nil
                // ピンチ終了後に残った1本指でパンが継続する場合、
                // translation の基準が二本指重心から切り替わって
                // 不連続になりうるため、パンの差分基準も破棄し、
                // 次のパンイベントで取り直させる（項目35レビュー中-2(b)）。
                panLastTranslationX = nil
            }
    }

    /// ドラッグでのパン（項目35で Charts 内蔵スクロールから自前実装へ）。
    /// 変換はイベント毎の移動量の差分を現在のウィンドウへ積み上げる。
    /// 差分の計算は `TideChartZoom.panDelta` に委ねる: ジェスチャが
    /// キャンセルされると `onEnded` が呼ばれず `panLastTranslationX` が
    /// 残ることがあるが、次回ジェスチャの初回イベントでは前回値との
    /// 差分が不連続になる（または前回値自体がない）ため、差分を 0 に
    /// 倒してジャンプを防ぐ（項目35レビュー中-1）。ピンチ進行中
    /// （pinchBase != nil）は二本指の重心移動をパンと誤認しないよう
    /// 更新を無視し、差分の基準だけ追従させる。minimumDistance は
    /// デフォルト（10pt）のままにし、ダブルタップ認識と競合させない。
    private func panGesture(plotWidth: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let translationX = value.translation.width
                guard translationX.isFinite else {
                    panLastTranslationX = nil
                    return
                }
                if pinchBase != nil {
                    panLastTranslationX = translationX
                    return
                }
                let delta = TideChartZoom.panDelta(
                    translationX: Double(translationX),
                    lastTranslationX: panLastTranslationX.map(Double.init))
                panLastTranslationX = translationX
                guard delta != 0 else { return }
                let window = TideChartZoom.pannedWindow(
                    rangeStart: data.dayStart,
                    rangeLength: data.rangeLength,
                    base: TideChartZoom.Window(
                        start: windowStart, length: visibleLength),
                    translationX: delta,
                    plotWidth: Double(plotWidth))
                windowStart = window.start
                visibleLength = window.length
            }
            .onEnded { _ in
                panLastTranslationX = nil
            }
    }

    /// 初期表示（範囲の末尾側・既定の表示幅）に戻す。
    private func resetZoom() {
        let initial = TideChartZoom.initialWindow(
            rangeStart: data.dayStart,
            rangeLength: data.rangeLength,
            initialLength: data.initialVisibleLength)
        visibleLength = initial.length
        windowStart = initial.start
        pinchBase = nil
        pinchLastMagnification = nil
        pinchBaseMagnification = 1
        pinchLastEventTime = nil
        panLastTranslationX = nil
    }

    private var chart: some View {
        Chart {
            ForEach(Array(data.rushes.enumerated()), id: \.offset) { _, rush in
                RectangleMark(
                    xStart: .value("ラッシュ開始", rush.startedAt),
                    xEnd: .value("ラッシュ終了", rush.endedAt)
                )
                .foregroundStyle(PhonePalette.action.opacity(0.13))
            }
            ForEach(data.hourly, id: \.time) { point in
                AreaMark(
                    x: .value("時刻", point.time),
                    y: .value("潮位", point.level)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(PhonePalette.tide.opacity(0.18))
            }
            ForEach(data.hourly, id: \.time) { point in
                LineMark(
                    x: .value("時刻", point.time),
                    y: .value("潮位", point.level)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(PhonePalette.tide)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            ForEach(data.events, id: \.time) { event in
                RuleMark(x: .value("満干潮", event.time))
                    .foregroundStyle(PhonePalette.textSub.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    // 項目31: 満潮/干潮ラベルが見切れないよう、注釈を
                    // グラフ領域内に収める（overflowResolution）うえで、
                    // プロット領域の上部にも余白を確保する（chartPlotStyle）。
                    .annotation(
                        position: .top, alignment: .center, spacing: 2,
                        overflowResolution: .init(
                            x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        Text(event.kind == .high ? "満潮" : "干潮")
                            .font(.system(size: 9))
                            .foregroundStyle(PhonePalette.textSub)
                    }
            }
            // ヒットは縁取りのある二重丸（外側=地色の大きい丸、内側=warn 色）。
            ForEach(data.hitPoints, id: \.id) { point in
                PointMark(
                    x: .value("ヒット", point.time),
                    y: .value("潮位", point.level)
                )
                .foregroundStyle(PhonePalette.surface)
                .symbolSize(130)
            }
            ForEach(data.hitPoints, id: \.id) { point in
                PointMark(
                    x: .value("ヒット", point.time),
                    y: .value("潮位", point.level)
                )
                .foregroundStyle(PhonePalette.warn)
                .symbolSize(55)
            }
        }
        // X スケールは分岐ごとに付ける（項目35: インライン＝全体範囲、
        // scrollable＝表示ウィンドウ。共有部分に置くと二重適用になる）。
        .chartXAxis {
            // 目盛り刻みは表示幅に応じて切り替える（拡大先でも時刻の
            // 目安が残るように。レビュー中-1）。インライン表示は
            // 全体幅で判定するため従来通り6時間刻みになる。
            let stride = TideChartZoom.axisStride(
                visibleLength: scrollable ? visibleLength : data.rangeLength)
            AxisMarks(
                values: .stride(
                    by: stride.unit == .hour ? .hour : .minute,
                    count: stride.count)
            ) { _ in
                AxisGridLine()
                AxisTick()
                if stride.unit == .hour {
                    AxisValueLabel(format: .dateTime.hour())
                } else {
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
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
        .chartPlotStyle { plotArea in
            plotArea.padding(.top, 10)
        }
    }
}

/// タイドグラフの拡大表示（項目31）。フルスクリーンで大きく表示し、
/// 横スクロールで期間をたどれる。ピンチで時間軸を拡大・縮小でき、
/// ダブルタップで初期表示に戻る（項目34（項目31の拡大表示への追加要望）2026-12-14）。
/// 背景・配色は夜の海パレットのまま。
struct TideZoomView: View {
    @Environment(\.dismiss) private var dismiss

    let data: TideChartData
    let stationName: String

    var body: some View {
        ZStack {
            PhonePalette.bg.ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Text("\(stationName) の潮位")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PhonePalette.text)
                    Spacer()
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(PhonePalette.accent)
                }

                TideChartView(data: data, scrollable: true)
                    .accessibilityIdentifier("tideZoomChart")
                    .frame(height: 400)
                    .padding(12)
                    .background(
                        PhonePalette.surface,
                        in: RoundedRectangle(cornerRadius: 10))

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(data.events, id: \.time) { event in
                            HStack {
                                Text(event.kind == .high ? "満潮" : "干潮")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(PhonePalette.text)
                                if let offsetLabel = Self.dayOffsetLabel(
                                    for: event.time, dayStart: data.dayStart) {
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
                        }
                    }
                }

                Text("ピンチで拡大・縮小、左右にスクロールして見られます（気象庁のデータを使用）")
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
            }
            .padding(16)
        }
    }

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

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = .asiaTokyo
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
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

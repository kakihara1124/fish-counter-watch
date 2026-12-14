import SwiftUI
import FishingCore

/// 設定タブ。
///
/// - 魚種マスタ（追加・改名・削除。改名は全記録に反映、削除しても履歴表示は残る）
/// - フィールドマスタ（魚種マスタと同じ作り。並び順ピッカーなし＝登録順）
/// - キープ上限アラート（既定は OFF。ON の場合だけ Watch 開始画面に表示）
/// - サイズ単位 cm／inch、夜間モード（自動／ON／OFF）
/// - プラン（現在のプラン表示・購入・復元・管理。判定は SubscriptionManager）
struct SettingsView: View {
    @Environment(PhoneModel.self) private var model

    @AppStorage(PhoneSettingsKey.sizeUnit) private var sizeUnit: SizeUnit = .centimeter
    @AppStorage(PhoneSettingsKey.keepLimitDefaultEnabled) private var limitDefaultEnabled = false
    @AppStorage(PhoneSettingsKey.keepLimitDefaultValue) private var limitDefaultValue = 10
    @AppStorage(PhoneSettingsKey.speciesSortMode) private var sortMode: SpeciesSortMode = .frequency

    @State private var nightMode: NightModeSetting = NightMode.setting
    @State private var newSpeciesName = ""
    @State private var editingSpeciesID: UUID?
    @State private var editingName = ""
    @State private var renameError: String?
    @State private var pendingDeleteSpeciesID: UUID?
    @State private var newFieldName = ""
    @State private var editingFieldID: UUID?
    @State private var fieldEditingName = ""
    @State private var fieldRenameError: String?
    @State private var pendingDeleteFieldID: UUID?
    @State private var confirmDeleteAll = false
    @State private var deleteAllResultText: String?
    // 書き出しの共有行は JSON / CSV で別々に持つ（2026-12-11 実機
    // フィードバック項目5: 以前は1つの状態を共有していたため、片方を
    // 押すともう片方の共有行の表記まで変わって見えた）。
    @State private var jsonExportURL: URL?
    @State private var csvExportURL: URL?
    // 書き出しは成功したらその場で共有シートを開く（行が増えるだけだと
    // 無反応に見える。2026-12-12 実機フィードバックの共有導線と同方針）。
    // 失敗時は exportFailed でメッセージを出す。
    @State private var shareFilePayload: ShareFilePayload?
    @State private var exportFailed = false

    var body: some View {
        List {
            guideSection
            speciesSection
            fieldSection
            limitSection
            displaySection
            planSection
            dataSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.bg)
        .navigationTitle("設定")
        .onAppear { model.reload() }
        .sheet(item: $shareFilePayload) { payload in
            ActivityShareSheet(items: [payload.url])
        }
    }

    // MARK: - 使い方

    /// 使い方ガイドへの導線（List 先頭）。説明文はガイド側に集約し、
    /// ここには導線だけを置く。
    private var guideSection: some View {
        Section {
            NavigationLink {
                GuideView()
            } label: {
                Text("使い方ガイド")
                    .foregroundStyle(PhonePalette.text)
            }
            .phoneListRow()
        } header: {
            Text("使い方").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 魚種マスタ

    private var speciesSection: some View {
        Section {
            Picker("並び順", selection: $sortMode) {
                Text("頻度順").tag(SpeciesSortMode.frequency)
                Text("50音順").tag(SpeciesSortMode.name)
                Text("登録順").tag(SpeciesSortMode.manual)
            }
            .pickerStyle(.segmented)
            .phoneListRow()

            ForEach(model.orderedCandidates(mode: sortMode), id: \.id) { species in
                speciesRow(species)
            }

            HStack {
                TextField("魚種名を入力（例: アオリイカ）", text: $newSpeciesName)
                Button("追加") {
                    model.addSpecies(name: newSpeciesName)
                    newSpeciesName = ""
                }
                .disabled(newSpeciesName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .foregroundStyle(PhonePalette.accent)
            }
            .phoneListRow()
        } header: {
            Text("魚種マスタ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("名前の変更は過去の記録にも反映されます。削除しても過去の記録の表示は残ります。並び順は Watch の魚種リストにも反映されます。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    @ViewBuilder
    private func speciesRow(_ species: Species) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if editingSpeciesID == species.id {
                    TextField("魚種名", text: $editingName)
                        .textFieldStyle(.roundedBorder)
                    Button("保存") {
                        if model.renameSpecies(id: species.id, to: editingName) {
                            editingSpeciesID = nil
                            renameError = nil
                        } else {
                            renameError = "同名の魚種があります"
                        }
                    }
                    .foregroundStyle(PhonePalette.accent)
                    Button("キャンセル") {
                        editingSpeciesID = nil
                        renameError = nil
                    }
                    .foregroundStyle(PhonePalette.textSub)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(species.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PhonePalette.text)
                        Text("累計 \(model.cumulativeCounts[species.id] ?? 0) 匹")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                    }
                    Spacer()
                    Button("編集") {
                        editingSpeciesID = species.id
                        editingName = species.name
                        renameError = nil
                        pendingDeleteSpeciesID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.accent)
                    .buttonStyle(.plain)
                    Button("削除") {
                        pendingDeleteSpeciesID = (pendingDeleteSpeciesID == species.id) ? nil : species.id
                        editingSpeciesID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.danger)
                    .buttonStyle(.plain)
                }
            }
            if editingSpeciesID == species.id, let renameError {
                Text(renameError)
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.danger)
            }
            if pendingDeleteSpeciesID == species.id {
                HStack(spacing: 12) {
                    Button("この魚種を削除する") {
                        model.deleteSpecies(id: species.id)
                        pendingDeleteSpeciesID = nil
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PhonePalette.danger)
                    Button("キャンセル") {
                        pendingDeleteSpeciesID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                }
            }
        }
        .phoneListRow()
    }

    // MARK: - フィールドマスタ

    /// 魚種マスタと同じ作り（並び順ピッカーは付けない。表示は登録順）。
    private var fieldSection: some View {
        Section {
            ForEach(model.fields, id: \.id) { field in
                fieldRow(field)
            }

            HStack {
                TextField("フィールド名を入力（例: 堤防）", text: $newFieldName)
                Button("追加") {
                    model.addField(name: newFieldName)
                    newFieldName = ""
                }
                .disabled(newFieldName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .foregroundStyle(PhonePalette.accent)
            }
            .phoneListRow()
        } header: {
            Text("フィールドマスタ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("名前の変更は過去の記録にも反映されます。削除しても過去の記録の表示は残ります。Watchの開始画面で釣行ごとに選べます。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    @ViewBuilder
    private func fieldRow(_ field: Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if editingFieldID == field.id {
                    TextField("フィールド名", text: $fieldEditingName)
                        .textFieldStyle(.roundedBorder)
                    Button("保存") {
                        if model.renameField(id: field.id, to: fieldEditingName) {
                            editingFieldID = nil
                            fieldRenameError = nil
                        } else {
                            fieldRenameError = "同名のフィールドがあります"
                        }
                    }
                    .foregroundStyle(PhonePalette.accent)
                    Button("キャンセル") {
                        editingFieldID = nil
                        fieldRenameError = nil
                    }
                    .foregroundStyle(PhonePalette.textSub)
                } else {
                    Text(field.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(PhonePalette.text)
                    Spacer()
                    Button("編集") {
                        editingFieldID = field.id
                        fieldEditingName = field.name
                        fieldRenameError = nil
                        pendingDeleteFieldID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.accent)
                    .buttonStyle(.plain)
                    Button("削除") {
                        pendingDeleteFieldID = (pendingDeleteFieldID == field.id) ? nil : field.id
                        editingFieldID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.danger)
                    .buttonStyle(.plain)
                }
            }
            if editingFieldID == field.id, let fieldRenameError {
                Text(fieldRenameError)
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.danger)
            }
            if pendingDeleteFieldID == field.id {
                HStack(spacing: 12) {
                    Button("このフィールドを削除する") {
                        model.deleteField(id: field.id)
                        pendingDeleteFieldID = nil
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PhonePalette.danger)
                    Button("キャンセル") {
                        pendingDeleteFieldID = nil
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(PhonePalette.textSub)
                }
            }
        }
        .phoneListRow()
    }

    // MARK: - キープ上限の既定値

    private var limitSection: some View {
        Section {
            Toggle("キープ上限アラート", isOn: $limitDefaultEnabled)
                .tint(PhonePalette.action)
                .phoneListRow()
            if limitDefaultEnabled {
                Stepper(value: $limitDefaultValue, in: 1...999) {
                    HStack {
                        Text("上限の既定値")
                            .foregroundStyle(PhonePalette.text)
                        Spacer()
                        Text("\(limitDefaultValue) 匹")
                            .monospacedDigit()
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
                .phoneListRow()
            }
        } header: {
            Text("キープ上限").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("OFFではWatchに表示されません。ONにするとWatchの開始画面に表示され、釣行ごとに切り替えられます。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    // MARK: - 表示・単位

    private var displaySection: some View {
        Section {
            Picker("サイズの単位", selection: $sizeUnit) {
                Text("cm").tag(SizeUnit.centimeter)
                Text("inch").tag(SizeUnit.inch)
            }
            .pickerStyle(.segmented)
            .phoneListRow()

            Picker("夜間モード", selection: nightModeBinding) {
                ForEach(NightModeSetting.allCases) { setting in
                    Text(setting.label).tag(setting)
                }
            }
            .pickerStyle(.segmented)
            .phoneListRow()
        } header: {
            Text("表示・単位").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("サイズの保存データはcmで保持し、表示と入力だけを切り替えます。夜間モードは Watch の表示にも反映されます。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    private var nightModeBinding: Binding<NightModeSetting> {
        Binding(
            get: { nightMode },
            set: { newValue in
                nightMode = newValue
                NightMode.setting = newValue
            }
        )
    }

    // MARK: - プラン（購入・復元・管理）

    private var planSection: some View {
        let subs = model.subscriptions
        return Section {
            // 現在のプラン
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("現在のプラン")
                        .font(.system(size: 12))
                        .foregroundStyle(PhonePalette.textSub)
                    Spacer()
                    Text(planName(subs.state.plan))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(PhonePalette.text)
                }
                Text(planStatusText(subs))
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.textSub)
            }
            .phoneListRow()

            // 初月解放の終了が近いときの案内（釣行中には出さない＝提示は設定画面のみ）
            if let days = subs.introDaysRemaining, days <= 7 {
                Text("プロ機能の無料期間はあと \(days) 日です。続ける場合は下のプランを選んでください。選ばなくても課金はされず、フリーに移行します。")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.warn)
                    .phoneListRow()
            }

            planProductRow(plan: .standard, name: "スタンダード", fallbackPrice: "年¥500",
                           detail: "魚種無制限／履歴無制限／上限アラート／夜間モード")
            planProductRow(plan: .pro, name: "プロ", fallbackPrice: "年¥1,500",
                           detail: "分析フルセット／潮汐・月齢／サイズ記録／CSV書き出し")

            Button {
                Task { await subs.restore() }
            } label: {
                HStack(spacing: 6) {
                    Text("購入を復元")
                    if subs.isRestoring {
                        ProgressView()
                    }
                }
            }
            .disabled(subs.isRestoring)
            .foregroundStyle(PhonePalette.accent)
            .phoneListRow()

            Button {
                Task { await subs.showManageSubscriptions() }
            } label: {
                HStack(spacing: 6) {
                    Text("サブスクリプションを管理")
                    if subs.isOpeningManageSubscriptions {
                        ProgressView()
                    }
                }
            }
            .disabled(subs.isOpeningManageSubscriptions)
            .foregroundStyle(PhonePalette.accent)
            .phoneListRow()

            if let notice = subs.notice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
        } header: {
            Text("プラン").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("全員プロでスタートし、最初の1ヶ月はプロ機能を無料で使えます（課金登録は不要です）。1ヶ月後にプランを選ぶまでは課金されません。購入したプランは期間終了の24時間前までに解約しない限り自動更新され、Apple IDに課金されます。プランの変更は解約不要で、上の各プランのボタンからそのまま切り替えられます（アップグレードはすぐに、ダウングレードは次回更新日から反映されます）。解約は「サブスクリプションを管理」からいつでもできます。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    private func planName(_ plan: SubscriptionPlan) -> String {
        switch plan {
        case .free: return "フリー"
        case .standard: return "スタンダード"
        case .pro: return "プロ"
        }
    }

    private func planStatusText(_ subs: SubscriptionManager) -> String {
        switch subs.state.source {
        case .introUnlock:
            if let days = subs.introDaysRemaining {
                return "初月解放中（無料）。あと \(days) 日で終了します"
            }
            return "初月解放中（無料）"
        case .purchase:
            if let expires = subs.state.purchaseExpiresAt {
                let formatter = DateFormatter()
                formatter.dateStyle = .medium
                formatter.timeStyle = .none
                return "購入中。次回更新は \(formatter.string(from: expires)) ごろです"
            }
            return "購入中"
        case .none:
            return "未購入です"
        }
    }

    @ViewBuilder
    private func planProductRow(plan: SubscriptionPlan, name: String, fallbackPrice: String, detail: String) -> some View {
        let subs = model.subscriptions
        let product = subs.product(for: plan)
        // 行表示は購入済みプラン（purchasedPlan）を正とする。有効プランは
        // 初月解放中は購入と食い違う（解放中にスタンダードを購入すると
        // 有効プランはプロのまま）ため、state だけで判定すると購入済みの
        // 行に「購入する」ボタンが出てしまう。
        let purchasedPlan = subs.purchasedPlan
        let isPurchased = purchasedPlan == plan
        let isEffective = subs.state.plan == plan
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PhonePalette.text)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(product?.displayPrice ?? fallbackPrice)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PhonePalette.text)
                if isPurchased {
                    // 購入済みプランの行。有効プランと一致すれば「利用中」、
                    // 解放中で有効プランが上位の間は「購入済み」。
                    Text(isEffective ? "利用中" : "購入済み")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PhonePalette.textSub)
                } else if let product {
                    Button(purchasedPlan != nil ? "変更する" : "購入する") {
                        Task { await subs.purchase(product) }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PhonePalette.accent)
                    if let purchasedPlan {
                        // 切替タイミングの補足（Apple の実挙動:
                        // アップグレードは即時、ダウングレードは次回更新日）。
                        Text(plan.rank > purchasedPlan.rank
                             ? "すぐに切り替わります"
                             : "次回更新日から切り替わります")
                            .font(.system(size: 11))
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
            }
        }
        .phoneListRow()
    }

    // MARK: - データ

    private var dataSection: some View {
        Section {
            if model.syncCoordinator.hasPendingRecords {
                Text("未同期 \(model.syncCoordinator.pendingCount) 件")
                    .foregroundStyle(PhonePalette.warn)
                    .phoneListRow()
            } else {
                Text("同期データは最新です")
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
            if let startupError = model.startupError {
                Text("ストアを開けなかったため、記録は保存されません（\(startupError)）")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.danger)
                    .phoneListRow()
            }

            // 全データ書き出し（JSON。全プラン可）
            Button("全データを書き出す（JSON）") {
                if let data = model.exportJSONData(),
                   let url = Self.writeExportFile(
                       data: data, name: "fish-counter-export.json") {
                    jsonExportURL = url
                    exportFailed = false
                    shareFilePayload = ShareFilePayload(url: url)
                } else {
                    exportFailed = true
                }
            }
            .foregroundStyle(PhonePalette.accent)
            .phoneListRow()

            if let jsonExportURL {
                ShareLink(item: jsonExportURL) {
                    Text("JSONを共有")
                }
                .foregroundStyle(PhonePalette.accent)
                .phoneListRow()
            }

            // CSV 書き出し（Pro のみ。表示の出し分けに加え、実行側でも
            // PhoneModel.exportCSVString が FeatureGate で守る）
            if FeatureGate.canExportCSV(plan: model.entitlement.plan) {
                Button("CSVで書き出す") {
                    if let csv = model.exportCSVString(),
                       let url = Self.writeExportFile(
                           data: Data(csv.utf8), name: "fish-counter-export.csv") {
                        csvExportURL = url
                        exportFailed = false
                        shareFilePayload = ShareFilePayload(url: url)
                    } else {
                        exportFailed = true
                    }
                }
                .foregroundStyle(PhonePalette.accent)
                .phoneListRow()
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text("CSVで書き出す（プロで利用できます）")
                        .font(.system(size: 14))
                }
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
            }

            if let csvExportURL {
                ShareLink(item: csvExportURL) {
                    Text("CSVを共有")
                }
                .foregroundStyle(PhonePalette.accent)
                .phoneListRow()
            }

            if exportFailed {
                Text("書き出しに失敗しました。もう一度お試しください。")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.danger)
                    .phoneListRow()
            }

            // 全データ削除（ページ内2段階確認。ダイアログは使わない）
            if confirmDeleteAll {
                Text("釣行・ヒット・場所と、カスタム魚種を含む魚種マスタ・フィールドマスタを全て削除します。Watch にも削除が同期されます。初回起動日とプラン（課金状態）は削除されません。この操作は取り消せません。Watchで釣行中の場合は、先にWatchで釣行を終了してください。")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.danger)
                    .phoneListRow()
                Button("本当に全データを削除する") {
                    // 完了表示は削除の実結果に基づく（中-4 対応:
                    // 失敗を成功表示にしない）。
                    let outcome = model.deleteAllData()
                    if let result = outcome.result {
                        deleteAllResultText = "削除しました（釣行 \(result.tripCount) 件・ヒット \(result.hitCount) 件・場所 \(result.placeCount) 件・魚種 \(result.speciesCount) 件・フィールド \(result.fieldCount) 件）。"
                    } else {
                        deleteAllResultText = "削除に失敗しました。もう一度お試しください。"
                    }
                    confirmDeleteAll = false
                    jsonExportURL = nil
                    csvExportURL = nil
                }
                .fontWeight(.bold)
                .foregroundStyle(PhonePalette.danger)
                .phoneListRow()
                Button("キャンセル") {
                    confirmDeleteAll = false
                }
                .foregroundStyle(PhonePalette.textSub)
                .phoneListRow()
            } else {
                Button("全データを削除") {
                    confirmDeleteAll = true
                    deleteAllResultText = nil
                }
                .foregroundStyle(PhonePalette.danger)
                .phoneListRow()
            }
            if let deleteAllResultText {
                Text(deleteAllResultText)
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.textSub)
                    .phoneListRow()
            }
        } header: {
            Text("データ").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("データは端末内とiCloudに保存します。サーバーは使いません。書き出しに GPS 座標は含まれません（場所は名前のみ）。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    /// 書き出しデータを共有用の一時ファイルへ書く。
    private static func writeExportFile(data: Data, name: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

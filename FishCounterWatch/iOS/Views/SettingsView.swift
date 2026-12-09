import SwiftUI
import FishingCore

/// 設定タブ。
///
/// - 魚種マスタ（追加・改名・削除。改名は全記録に反映、削除しても履歴表示は残る）
/// - キープ上限アラートの既定値（既定は OFF）
/// - サイズ単位 cm／inch、夜間モード（自動／ON／OFF）
/// - プラン表示（フェーズAでは表示のみ）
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

    var body: some View {
        List {
            speciesSection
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
            Text("魚種マスタ").foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("改名は過去の記録にも反映されます。削除しても過去の記録の表示は残ります。並び順は Watch の魚種リストにも反映されます。")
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
                    Button("改名") {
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

    // MARK: - キープ上限の既定値

    private var limitSection: some View {
        Section {
            Toggle("キープ上限アラート", isOn: $limitDefaultEnabled)
                .tint(PhonePalette.action)
                .phoneListRow()
            Stepper(value: $limitDefaultValue, in: 1...999) {
                HStack {
                    Text("上限の既定値")
                    Spacer()
                    Text("\(limitDefaultValue) 匹")
                        .monospacedDigit()
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
            .phoneListRow()
        } header: {
            Text("キープ上限").foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("既定はOFFです。この既定値は Watch の開始画面に反映されます。釣行ごとに開始画面でも切り替えられます。")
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
            Text("表示・単位").foregroundStyle(PhonePalette.textSub)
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

    // MARK: - プラン（フェーズAは表示のみ）

    private var planSection: some View {
        Section {
            planRow("フリー", "¥0", "魚種1つまで／履歴30日まで／総数カウント")
            planRow("スタンダード", "年¥500", "魚種無制限／履歴無制限／上限アラート／夜間モード")
            planRow("プロ", "年¥1,500", "分析フルセット／潮汐・月齢／サイズ記録／CSV書き出し")
        } header: {
            Text("プラン").foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("全員プロでスタートし、最初の1ヶ月は無料です。1ヶ月後にプランを選ぶまでは課金されません。購入機能は今後のフェーズで提供します。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }

    private func planRow(_ name: String, _ price: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PhonePalette.text)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(PhonePalette.textSub)
            }
            Spacer()
            Text(price)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PhonePalette.text)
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
                    .font(.caption)
                    .foregroundStyle(PhonePalette.danger)
                    .phoneListRow()
            }
        } header: {
            Text("データ").foregroundStyle(PhonePalette.textSub)
        } footer: {
            Text("データは端末内とiCloudに保存します。サーバーは使いません。")
                .foregroundStyle(PhonePalette.textSub)
        }
    }
}

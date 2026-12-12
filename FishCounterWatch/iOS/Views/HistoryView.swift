import SwiftUI
import FishingCore

/// 履歴タブ。釣行一覧（新しい順）＋手動記録（ゼロ釣行を含む）の入口。
struct HistoryView: View {
    @Environment(PhoneModel.self) private var model
    @State private var showManualForm = false

    var body: some View {
        List {
            Section {
                Button {
                    showManualForm = true
                } label: {
                    HStack {
                        Image(systemName: "plus.circle")
                        Text("釣行を記録する（0匹の釣行も含む）")
                    }
                    .foregroundStyle(PhonePalette.accent)
                }
                .phoneListRow()
            }

            if model.trips.isEmpty {
                Section {
                    Text("まだ記録がありません。")
                        .foregroundStyle(PhonePalette.textSub)
                        .phoneListRow()
                }
            } else {
                Section {
                    ForEach(model.trips, id: \.id) { trip in
                        if model.isTripLocked(trip) {
                            LockedTripRowView(trip: trip)
                                .phoneListRow()
                        } else {
                            NavigationLink(value: trip.id) {
                                TripRowView(trip: trip)
                            }
                            .phoneListRow()
                        }
                    }
                } header: {
                    Text("釣行 \(model.trips.count) 件")
                        .phoneSectionHeader()
                        .foregroundStyle(PhonePalette.textSub)
                } footer: {
                    if model.trips.contains(where: { model.isTripLocked($0) }) {
                        Text("フリーでは30日より前の履歴はロックされます。記録自体は残っており、スタンダード／プロに加入すると再び表示されます。")
                            .foregroundStyle(PhonePalette.textSub)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.bg)
        .navigationTitle("履歴")
        .navigationDestination(for: UUID.self) { tripID in
            TripDetailView(tripID: tripID)
        }
        .sheet(isPresented: $showManualForm) {
            ManualTripFormView()
        }
        .onAppear { model.reload() }
        .refreshable { model.reload() }
    }
}

/// プランでロックされた釣行の行（フリーの履歴30日制限）。
///
/// 日付だけは示し、中身（匹数・魚種・場所）は見せない。タップしても
/// 詳細には進まない（ロックは表示だけの話で、データは残っている）。
struct LockedTripRowView: View {
    let trip: Trip

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(TripDateText.day(trip.startedAt, timeZoneID: trip.timeZoneID))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PhonePalette.textSub)
                Text("30日より前の履歴はロックされています")
                    .font(.system(size: 12))
                    .foregroundStyle(PhonePalette.textSub)
            }
            Spacer()
            Image(systemName: "lock.fill")
                .font(.system(size: 13))
                .foregroundStyle(PhonePalette.textSub)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// 手動記録フォーム（ゼロ釣行の記録が主目的）。
///
/// 日付・種別・場所・匹数を入れて1件の終了済み釣行を作る。
/// 匹数が 0 でも釣行として残り、分析の母数に入る。
struct ManualTripFormView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var startedAt: Date = {
        var calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .hour, value: 6, to: today) ?? Date()
    }()
    @State private var endedAt: Date = {
        var calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .hour, value: 12, to: today) ?? Date()
    }()
    @State private var kind: TripKind = .boat
    @State private var placeChoice: PlaceChoice = .none
    @State private var newPlaceName = ""
    @State private var count = 0
    @State private var speciesID: UUID?

    private enum PlaceChoice: Hashable {
        case none
        case existing(UUID)
        case new
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("開始", selection: $startedAt, displayedComponents: [.date, .hourAndMinute])
                    DatePicker("終了", selection: $endedAt, in: startedAt..., displayedComponents: [.date, .hourAndMinute])
                } header: {
                    Text("日時").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
                }
                Section {
                    Picker("種別", selection: $kind) {
                        ForEach(TripKind.allCases, id: \.self) { kind in
                            Text(kind.phoneLabel).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("種別").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
                }
                Section {
                    Picker("場所", selection: $placeChoice) {
                        Text("未設定").tag(PlaceChoice.none)
                        ForEach(model.places, id: \.id) { place in
                            Text(place.name).tag(PlaceChoice.existing(place.id))
                        }
                        Text("新規入力").tag(PlaceChoice.new)
                    }
                    if placeChoice == .new {
                        TextField("場所名（例: 東京湾・タイ船）", text: $newPlaceName)
                    }
                } header: {
                    Text("場所").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
                }
                Section {
                    Stepper(value: $count, in: 0...999) {
                        HStack {
                            Text("匹数")
                                .foregroundStyle(PhonePalette.text)
                            Spacer()
                            Text("\(count) 匹")
                                .monospacedDigit()
                                .foregroundStyle(PhonePalette.textSub)
                        }
                    }
                    if count > 0 {
                        Picker("魚種", selection: $speciesID) {
                            Text("選択してください").tag(UUID?.none)
                            ForEach(model.orderedCandidates(mode: .frequency), id: \.id) { species in
                                Text(species.name).tag(UUID?.some(species.id))
                            }
                        }
                    }
                } header: {
                    Text("匹数").phoneSectionHeader().foregroundStyle(PhonePalette.textSub)
                }
            }
            .navigationTitle("釣行を記録する")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("記録する") { save() }
                        .disabled(count > 0 && speciesID == nil)
                }
            }
            .onAppear {
                if speciesID == nil {
                    speciesID = model.orderedCandidates(mode: .frequency).first?.id
                }
            }
        }
    }

    private func save() {
        let placeID: UUID?
        let newName: String?
        switch placeChoice {
        case .none:
            placeID = nil
            newName = nil
        case .existing(let id):
            placeID = id
            newName = nil
        case .new:
            placeID = nil
            newName = newPlaceName
        }
        model.recordManualTrip(
            kind: kind,
            startedAt: startedAt,
            endedAt: endedAt,
            placeID: placeID,
            newPlaceName: newName,
            speciesID: speciesID,
            count: count
        )
        dismiss()
    }
}

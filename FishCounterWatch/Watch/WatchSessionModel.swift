import Foundation
import FishingCore

/// Watch 側の画面状態と操作を束ねる ViewModel。
///
/// データの読み書きは全て FishingCore の `TripRepository` 経由（操作のたびに
/// 即時 save される）。本クラスは「いま表示すべき状態」のキャッシュを持ち、
/// 操作のたびにリポジトリから読み直して、表示と実データを一致させる。
///
/// 画面遷移は状態機械で管理する（IA の遷移原則）:
/// - 起動時、釣行中なら即 W2（開始済みを思い出させない）
/// - W2 から行けるのは W3（魚種切替）と W4（終了）だけ
/// - W5 は W2 の上に重なるアラート（独立画面ではない）
@MainActor
@Observable
final class WatchSessionModel {

    /// Watch の画面（W5 はオーバーレイのため含まない）。
    enum Screen {
        case start          // W1 釣行開始
        case startSpecies   // W1B 本命選択（全魚種リスト）
        case createSpecies  // 魚種の新規作成（W1B / W3 のリストから遷移）
        case startField     // W1C フィールド選択（全フィールドリスト）
        case counter        // W2 カウンター
        case switchSpecies  // W3 魚種切替（全魚種リスト＋現在数）
        case finish         // W4 終了確認
        case finishSummary  // W4B 終了直後のサマリー
    }

    private let appModel: AppModel
    private var repository: TripRepository { appModel.repository }
    /// 魚種の新規作成画面の遷移元リスト（.startSpecies / .switchSpecies）。
    /// 作成画面から「戻る」先と、作成後の選択動作の分岐に使う。
    private var speciesListOrigin: Screen = .startSpecies
    /// 開始時 GPS の取得（M7b）。開始はブロックせず、取れたら後追い保存する。
    private let locationProvider = WatchLocationProvider()

    // MARK: - 表示状態

    private(set) var screen: Screen = .start
    /// 終了確定直後に見せるサマリーの控え（確定時点の合計と魚種別内訳）。
    /// 確定で進行中データはクリアされるため、表示用に値だけを保持する
    /// （2026-12-12 実機フィードバック項目17）。
    private(set) var finishSummary: (total: Int, rows: [(speciesID: UUID, name: String, count: Int)])?
    /// 選択候補に出せる魚種（論理削除済みを除く）。
    private(set) var candidates: [Species] = []
    /// 選択候補に出せるフィールド（論理削除済みを除く、sortOrder 昇順）。
    private(set) var fieldCandidates: [Field] = []
    /// フィールド ID → 表示名のキャッシュ（削除済みフィールドの名前も解決する）。
    private(set) var fieldNames: [UUID: String] = [:]
    /// 進行中の釣行。nil は「釣行していない」。
    private(set) var trip: Trip?
    /// 現在の釣行の Hit（論理削除済みを含む。集計は Domain 層が有効分だけ数える）。
    private(set) var hits: [Hit] = []
    /// 現在の魚種（カウンター主表示の魚種）。釣行中のみ意味を持つ。
    private(set) var currentSpeciesID: UUID?
    /// 魚種 ID → 表示名のキャッシュ（削除済み魚種の名前も解決する）。
    private(set) var speciesNames: [UUID: String] = [:]
    /// 現在の釣行を除いた累計ヒット数（頻度順ソート用）。
    private var cumulativeCounts: [UUID: Int] = [:]

    // W1 の入力状態
    /// 本命魚種（開始時に選ばれている魚種）。
    var selectedSpeciesID: UUID?
    /// 選択中のフィールド（開始時に選ばれているフィールド）。
    /// 既定は前回使用したフィールド、無ければ候補の先頭。
    var selectedFieldID: UUID?
    /// W1 に上限行そのものを出すか。iPhone 設定 ON の場合だけ表示する
    /// （2026-12-10 の変更）。釣行ごとの ON/OFF とは別に保持する。
    private(set) var limitRowPresentation: KeepLimitStartRowPresentation = .hidden
    /// その釣行でキープ上限を使うか。設定 ON のとき設定値を初期状態とし、
    /// W1 でその釣行だけ切り替えられる。OFF にしても上限行は消えない。
    var limitEnabled = false
    /// キープ上限の値。設定 ON のときは配信された設定値を初期値にする。
    var limitValue = 10

    /// 魚種リストの並び順（配信があれば配信値、無ければ頻度順）。
    private(set) var sortMode: SpeciesSortMode = .frequency
    /// 復帰時の再読込で、未変更の設定により W1 の釣行ごとの編集を
    /// 巻き戻さないための直近適用値。
    private var hasAppliedStartDefaults = false
    private var lastAppliedDeliveredSettings: AppSettings?
    private var lastAppliedPlan: SubscriptionPlan?

    /// プラン判定（iPhone から配信された最新結果）。未受信なら制限なし。
    var currentPlan: SubscriptionPlan { DeliveredEntitlement.currentPlan }

    /// 進行中の釣行に適用するプラン。開始時点のプランを写し取って保持する
    /// （技術設計書 §3.3: 釣行中のプラン変更で進行中 Trip の操作を妨げない。
    /// 制限の適用は次回釣行開始時から）。復元時は開始時に保存した写しを読む。
    private(set) var tripPlan: SubscriptionPlan = .pro

    /// 表示中の上限行がプランでロックされているか。
    var isLimitLocked: Bool { limitRowPresentation == .locked }

    // フィードバック表示
    /// W5 上限アラートを表示するか。
    private(set) var showLimitAlert = false
    /// 初回開始時の位置情報の説明シートを表示するか（W1 がシートとして出す）。
    var showLocationExplanation = false
    /// 節目・Undo の一瞬表示メッセージ。
    private(set) var flashMessage: String?
    private var flashToken = 0

    /// 夜間表示かどうか（設定は端末ローカル。NightMode 参照）。
    private(set) var isNight = NightMode.isNight()

    init(appModel: AppModel) {
        self.appModel = appModel
        let savedLimit = UserDefaults.standard.integer(forKey: "watch.lastLimitValue")
        if savedLimit > 0 {
            limitValue = savedLimit
        }
    }

    // MARK: - 派生値

    var palette: WatchPalette { WatchPalette(isNight: isNight) }

    /// 総数（上がった数。リリース込み）。
    var totalCount: Int { CatchStats.totalCount(hits) }
    /// キープ数（上限判定の母数）。
    var keptCount: Int { CatchStats.keptCount(hits) }
    /// 魚種別カウント（現在の釣行）。
    var countsBySpecies: [UUID: Int] { CatchStats.countBySpecies(hits) }
    /// 現在の魚種の数（カウンター主表示。魚種ごとに 0 から）。
    var currentCount: Int {
        currentSpeciesID.map { CatchStats.count(hits, forSpecies: $0) } ?? 0
    }
    /// この釣行に上限があるか。
    var hasLimit: Bool { KeepLimitPresentation.showsCounterLimitUI(tripKeepLimit: trip?.keepLimit) }
    /// 上限の状態（未満／接近／到達）。
    var limitStatus: KeepLimitStatus {
        KeepLimit.status(keptCount: keptCount, limit: trip?.keepLimit)
    }
    /// 上限までの残りキープ数。制限なしなら nil。
    var remainingToLimit: Int? {
        KeepLimit.remaining(keptCount: keptCount, limit: trip?.keepLimit)
    }
    /// 上限の進捗（0...1）。
    var limitProgress: Double {
        guard let limit = trip?.keepLimit, limit > 0 else { return 0 }
        return min(1, Double(keptCount) / Double(limit))
    }

    /// 頻度順（累計ヒット数の多い順）に並べた候補。
    /// 累計には現在の釣行分も含める（表示順の材料であり、表示カウントとは別）。
    var orderedCandidates: [Species] {
        var counts = cumulativeCounts
        for (id, count) in countsBySpecies {
            counts[id, default: 0] += count
        }
        return SpeciesOrdering.sorted(candidates, counts: counts, mode: sortMode)
    }

    /// W4 の魚種別内訳（数の多い順、同数は名前順）。
    var breakdown: [(speciesID: UUID, name: String, count: Int)] {
        countsBySpecies
            .map { (speciesID: $0.key, name: name(for: $0.key), count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// 魚種 ID から表示名を引く（削除済みでも解決できる）。
    func name(for id: UUID?) -> String {
        guard let id else { return "—" }
        if let cached = speciesNames[id] { return cached }
        return (try? repository.speciesName(id: id)) ?? "不明"
    }

    /// フィールド ID から表示名を引く（削除済みでも解決できる）。
    func fieldName(for id: UUID?) -> String {
        guard let id else { return "—" }
        if let cached = fieldNames[id] { return cached }
        return (try? repository.fieldName(id: id)) ?? "不明"
    }

    // MARK: - 起動・復元

    /// 起動時の初期化。候補の読み込みと、進行中 Trip の復元を行う。
    /// 釣行中なら起動直後に W2 を表示する（IA の遷移原則）。
    func bootstrap() {
        // 同期受信の適用完了通知を購読する（重大-1 対応）。iPhone 側の
        // 事後修正・全データ削除が届いたら、セッション再読込と
        // スナップショット再書をここから行う。
        appModel.syncCoordinator.onDidApplyRemoteChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleRemoteChangeApplied()
            }
        }
        reloadCandidates()
        reloadFields()
        restoreActiveTrip()
        refreshCumulativeCounts()
        applyStartDefaults()
        refreshNight()
        if selectedSpeciesID == nil {
            selectedSpeciesID = lastUsedSpeciesID() ?? orderedCandidates.first?.id
        }
        resolveSelectedField()
        if trip != nil {
            screen = .counter
        }
        // 釣行中でない起動でも、直近釣行の表示値をコンプリケーションへ渡す。
        ComplicationSnapshotWriter.refresh(repository: repository)
    }

    /// 夜間判定を再評価する（自動モードの時刻跨ぎ・復帰時に呼ぶ）。
    /// 夜間モード自体がスタンダード以上の機能のため、プランでも門をかける。
    func refreshNight() {
        isNight = FeatureGate.canUseNightMode(plan: currentPlan) && NightMode.isNight()
    }

    /// W1 の夜間切替ボタン（2026-12-11 実機フィードバック項目1）。
    ///
    /// タップのたびに3状態を循環する:
    /// 設定に従う → 設定と逆向きに固定 → 設定と同じ向きに固定 → 設定に従う。
    /// 上書きは UserDefaults に残るため、釣行中（W2）・再起動後も維持される。
    /// iPhone 側の設定（自動／ON／OFF）は変更しない。プランで夜間モードが
    /// 使えない場合は ON 側への切替が反映されない
    /// （`refreshNight` のゲートが従来どおり効く）。
    ///
    /// 当初は「タップ＝反転、長押し＝上書き解除」にしていたが、長押し
    /// ジェスチャ（`onLongPressGesture`）が同じ画面の他ボタンのタップ
    /// 認識と競合し、本命ボタンが短タップで反応しなくなる実機不具合が
    /// 出たため（2026-12-12 実機フィードバック）、長押しは廃止して
    /// タップのサイクルに一本化した。
    func cycleNightMode() {
        let bySetting = NightMode.isNightBySetting()
        if let current = NightMode.watchOverride {
            // 設定と同じ向きの上書きは「解除して設定に戻す」、
            // 逆向きの上書きは「設定の向きに固定し直す」。
            NightMode.watchOverride = (current == bySetting) ? nil : bySetting
        } else {
            NightMode.watchOverride = !bySetting
        }
        refreshNight()
    }

    /// 夜間モードがプランで使えるか（W1 の切替ボタンの表示ゲート。
    /// 独立レビュー 中 指摘: フリーでは押しても表示が変わらず、上書きだけが
    /// 残留してしまうため、使えないプランではボタン自体を出さない）。
    var canUseNightMode: Bool {
        FeatureGate.canUseNightMode(plan: currentPlan)
    }

    /// Watch のその場上書きが付いているか（W1 切替ボタンの状態表示用）。
    var hasNightOverride: Bool {
        NightMode.watchOverride != nil
    }

    /// 配信された設定を W1 の初期値・並び順へ反映し直す（復帰時に呼ぶ）。
    /// 設定は iPhone 側でいつ変わるか分からないため、表示の節目で読み直す。
    func refreshDeliveredSettings() {
        applyStartDefaults()
        refreshNight()
    }

    /// 同期受信でストアが変わった後のセッション再構築（重大-1/-2 対応）。
    ///
    /// 同期コーディネータの適用完了通知と、フォアグラウンド復帰時の
    /// 両方から呼ばれる（受信が復帰前に届いていた場合の取りこぼし防止）。
    /// やること:
    /// - 魚種候補と累計を読み直す
    /// - 残留キー（削除済み魚種を指す `watch.lastSpeciesID`、削除済み
    ///   釣行の `watch.tripPlan.*`）を掃除する
    /// - 進行中釣行が（リモート削除・終了で）消えていたら W2 に留まらず
    ///   開始画面へ戻す。逆に釣行が届いていればその状態へ合わせる
    /// - コンプリケーションスナップショットを再書する
    func handleRemoteChangeApplied() {
        reloadCandidates()
        reloadFields()
        cleanUpStaleWatchKeys()
        resolveSelectedField()
        refreshCumulativeCounts()
        if let active = try? repository.activeTrip() {
            let isDifferentTrip = trip?.id != active.id
            if isDifferentTrip {
                tripPlan = storedTripPlan(for: active.id) ?? currentPlan
            }
            trip = active
            reloadTripData()
            // 釣行が生きている間はタップごとのGPS記録の継続更新を回す
            // （開始・復元経路と同じ。繰り返し呼んでよい: 開始時1回取得が
            // 進行中の間はプロバイダ側がフラグ設定だけを行い、取得中の
            // 距離フィルタには触らない）。
            locationProvider.startContinuousUpdates()
            if screen == .start || screen == .startSpecies || screen == .startField {
                screen = .counter
            } else if screen == .createSpecies,
                      speciesListOrigin == .startSpecies || isDifferentTrip {
                // 魚種作成画面が取り残される穴への対応:
                // - 開始前（W1B から）の作成中なら、釣行が届いた以上そのまま
                //   作成〜開始を続けると二重開始し得るため W2 へ寄せる。
                // - 釣行中切替（W3 から）の作成中は、届いた釣行が現在の釣行と
                //   同一なら作成画面に留まり（入力を破棄しない）、別物に
                //   差し替わった場合だけ W2 へ寄せる。
                screen = .counter
            }
        } else if trip != nil {
            // 進行中だった釣行がリモートで消えた（全データ削除・削除同期）。
            locationProvider.stopContinuousUpdates()
            clearTripPlan(for: trip!.id)
            trip = nil
            hits = []
            currentSpeciesID = nil
            showLimitAlert = false
            flashMessage = nil
            selectedSpeciesID = lastUsedSpeciesID() ?? orderedCandidates.first?.id
            screen = .start
            ComplicationSnapshotWriter.refresh(repository: repository)
        } else {
            // 釣行中でなくても、直近釣行の表示値が変わりうるため再書する。
            ComplicationSnapshotWriter.refresh(repository: repository)
        }
        refreshNight()
    }

    /// Watch ローカルに残る参照キーの掃除（重大-2 対応）。
    ///
    /// 論理削除された魚種を指す前回魚種と、存在しない／削除済み釣行の
    /// プラン写しは、次回開始時の誤動作（候補にない魚種で開始する等）の
    /// 元になるため、同期受信のたびに落とす。
    private func cleanUpStaleWatchKeys() {
        let defaults = UserDefaults.standard
        if let id = lastUsedSpeciesID(),
           let species = try? repository.speciesIncludingDeleted(id: id),
           species.isLogicallyDeleted {
            defaults.removeObject(forKey: "watch.lastSpeciesID")
            if selectedSpeciesID == id {
                selectedSpeciesID = nil
            }
        }
        if let id = lastUsedFieldID(),
           let field = try? repository.field(id: id),
           field.isLogicallyDeleted {
            defaults.removeObject(forKey: "watch.lastFieldID")
            if selectedFieldID == id {
                selectedFieldID = nil
            }
        }
        let planPrefix = "watch.tripPlan."
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(planPrefix) {
            let idPart = String(key.dropFirst(planPrefix.count))
            guard let tripID = UUID(uuidString: idPart) else {
                defaults.removeObject(forKey: key)
                continue
            }
            let stored = try? repository.trip(id: tripID)
            if stored == nil || stored?.isLogicallyDeleted == true {
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// W1 の初期状態を解決する: 配信された設定を優先し、無ければ端末
    /// ローカルの前回値にフォールバックする（`TripStartDefaults` が規則）。
    /// 釣行中は W1 を表示しないため、開始前の値だけを触る。
    private func applyStartDefaults(force: Bool = false) {
        let delivered = DeliveredSettings.current
        let plan = currentPlan
        if !force, hasAppliedStartDefaults,
           delivered == lastAppliedDeliveredSettings,
           plan == lastAppliedPlan {
            return
        }
        hasAppliedStartDefaults = true
        lastAppliedDeliveredSettings = delivered
        lastAppliedPlan = plan
        let initial = TripStartDefaults.initialLimit(
            delivered: delivered,
            lastUsedValue: savedLastLimitValue()
        )
        limitRowPresentation = KeepLimitPresentation.startRow(
            delivered: delivered,
            plan: plan
        )
        limitEnabled = initial.enabled
        limitValue = initial.value
        sortMode = TripStartDefaults.sortMode(delivered: delivered)
    }

    private func savedLastLimitValue() -> Int? {
        let saved = UserDefaults.standard.integer(forKey: "watch.lastLimitValue")
        return saved > 0 ? saved : nil
    }

    private func restoreActiveTrip() {
        guard let active = try? repository.activeTrip() else { return }
        trip = active
        // 適用プランは開始時の写しを優先し、無ければ現在の判定で代用する。
        tripPlan = storedTripPlan(for: active.id) ?? currentPlan
        reloadTripData()
        // 開始時に座標を取り逃したまま復元された釣行は、ここで再取得を
        // 試みる（項目30）。
        captureLocationIfNeeded()
        // 復元した釣行でもタップごとのGPS記録が効くよう、継続更新を回す。
        locationProvider.startContinuousUpdates()
    }

    private func storedTripPlan(for tripID: UUID) -> SubscriptionPlan? {
        UserDefaults.standard.string(forKey: "watch.tripPlan.\(tripID.uuidString)")
            .flatMap(SubscriptionPlan.init(rawValue:))
    }

    private func saveTripPlan(_ plan: SubscriptionPlan, for tripID: UUID) {
        UserDefaults.standard.set(plan.rawValue, forKey: "watch.tripPlan.\(tripID.uuidString)")
    }

    private func clearTripPlan(for tripID: UUID) {
        UserDefaults.standard.removeObject(forKey: "watch.tripPlan.\(tripID.uuidString)")
    }

    private func reloadCandidates() {
        candidates = (try? repository.speciesCandidates()) ?? []
        rebuildNameCache()
    }

    private func reloadFields() {
        fieldCandidates = (try? repository.fields()) ?? []
        rebuildFieldNameCache()
    }

    /// 選択中フィールドの解決: 候補に残っていれば維持し、無ければ
    /// 前回使用したフィールド（候補に残っている場合）、それも無ければ
    /// 候補の先頭にする。候補が0件なら nil（フィールドなしで開始できる）。
    private func resolveSelectedField() {
        if let id = selectedFieldID,
           fieldCandidates.contains(where: { $0.id == id }) {
            return
        }
        if let id = lastUsedFieldID(),
           fieldCandidates.contains(where: { $0.id == id }) {
            selectedFieldID = id
            return
        }
        selectedFieldID = fieldCandidates.first?.id
    }

    private func rebuildFieldNameCache() {
        var map: [UUID: String] = [:]
        for field in fieldCandidates {
            map[field.id] = field.name
        }
        if let selected = selectedFieldID, map[selected] == nil,
           let resolved = try? repository.fieldName(id: selected) {
            map[selected] = resolved
        }
        if let tripField = trip?.fieldID, map[tripField] == nil,
           let resolved = try? repository.fieldName(id: tripField) {
            map[tripField] = resolved
        }
        fieldNames = map
    }

    private func reloadTripData() {
        defer {
            // W0 コンプリケーションの表示値スナップショットを最新化する
            // （+1・Undo・リリース・切替・復元の全経路がここを通る）。
            ComplicationSnapshotWriter.refresh(repository: repository)
        }
        guard let trip else {
            hits = []
            currentSpeciesID = nil
            return
        }
        hits = (try? repository.hits(tripID: trip.id)) ?? []
        currentSpeciesID = try? repository.currentSpeciesID(forTrip: trip.id)
        rebuildNameCache()
        rebuildFieldNameCache()
    }

    private func refreshCumulativeCounts() {
        let all = (try? repository.allValidHits()) ?? []
        var counts = CatchStats.countBySpecies(all)
        // 現在の釣行分は orderedCandidates 側で加算するため、ここでは差し引く。
        for (id, count) in countsBySpecies {
            counts[id, default: 0] -= count
        }
        cumulativeCounts = counts
    }

    private func rebuildNameCache() {
        var map: [UUID: String] = [:]
        for species in candidates {
            map[species.id] = species.name
        }
        for hit in hits where map[hit.speciesID] == nil {
            if let resolved = try? repository.speciesName(id: hit.speciesID) {
                map[hit.speciesID] = resolved
            }
        }
        if let current = currentSpeciesID, map[current] == nil,
           let resolved = try? repository.speciesName(id: current) {
            map[current] = resolved
        }
        speciesNames = map
    }

    // MARK: - 画面遷移（振動はさせない）

    func goToStartSpecies() {
        reloadCandidates()
        screen = .startSpecies
    }

    func goToStartField() {
        reloadFields()
        resolveSelectedField()
        screen = .startField
    }

    func goToSwitchSpecies() {
        reloadCandidates()
        screen = .switchSpecies
    }

    func goToFinish() {
        screen = .finish
    }

    func backToCounter() {
        screen = .counter
    }

    /// 魚種リストから戻る（W1B → W1、W3 → W2）。
    func backFromSpeciesList() {
        screen = (screen == .startSpecies) ? .start : .counter
    }

    /// フィールドリストから戻る（W1C → W1）。
    func backFromFieldList() {
        screen = .start
    }

    // MARK: - 魚種の新規作成（リストからその場で追加）

    /// 魚種リスト（W1B / W3）から新規作成画面へ。遷移元を記録しておき、
    /// キャンセル・作成後の戻り先と選択動作の分岐に使う。
    func goToCreateSpecies() {
        guard screen == .startSpecies || screen == .switchSpecies else { return }
        speciesListOrigin = screen
        screen = .createSpecies
    }

    /// 新規作成をやめて、遷移元のリストへ戻る。
    func cancelCreateSpecies() {
        screen = speciesListOrigin
    }

    /// 魚種を作成し、そのまま選択まで進める。
    ///
    /// 同名の有効な魚種が既にあれば、リポジトリが新規作成せず既存を返す
    /// ため、ここではそのまま「既存を選んだ」動作になる。
    /// 作成自体は全プランで可能（魚種マスタの編集はフリーでも可）。
    /// ただしフリー釣行中で本命以外の魚種はプランでロックされるため、
    /// その場合は選択せず一覧へ戻す（作成した魚種はロック行として
    /// 一覧に出る。既存のロック行と同じ扱い）。
    func createSpeciesAndSelect(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let species: Species
        do {
            species = try repository.addSpecies(name: trimmed)
        } catch {
            // 作成できなければ遷移元のリストへ戻る（現場では再試行が最速）。
            screen = speciesListOrigin
            return
        }
        reloadCandidates()
        // 分岐の決定は FishingCore の純関数 `SpeciesCreationDecision` に委ねる
        // （単体テストで固定済み）。ここでは画面遷移の実処理だけを行う。
        let origin: SpeciesCreationOrigin =
            speciesListOrigin == .switchSpecies ? .switching : .startSelection
        if SpeciesCreationDecision.outcome(
            origin: origin, isPlanLocked: isSpeciesLocked(species.id)
        ) == .returnToListOnly {
            // ロックされる魚種は選択せず、遷移元のリストへ戻す
            // （作成した魚種はロック行として一覧に出る）。
            screen = speciesListOrigin
            return
        }
        // chooseSpecies は現在の screen で分岐するため、先に遷移元の
        // リストへ戻してから呼ぶ（開始前なら本命設定、釣行中なら切替）。
        screen = speciesListOrigin
        chooseSpecies(species.id)
    }

    // MARK: - W1: 釣行開始

    /// 上限ステッパー。その釣行だけ OFF のまま触ったら自動で ON にする
    /// （プロトタイプで確定した挙動: OFF でもステッパーは効く）。
    /// 行が非表示・ロック中の間は操作を受け付けない。
    func stepLimit(_ delta: Int) {
        guard limitRowPresentation == .editable else { return }
        if !limitEnabled {
            limitEnabled = true
        }
        limitValue = min(999, max(1, limitValue + delta))
    }

    /// 釣行を開始する。振動はさせない（画面遷移扱い）。
    ///
    /// 初回のみ、開始の前に位置情報の説明シートを挟む（要件 M7b の
    /// 許可フロー: 文脈付きの説明 → OS の許可）。シートを出した場合は
    /// 開始を保留し、シート側の選択（`confirmLocationExplanation` /
    /// `startWithoutLocation`）で実際の開始に進む。
    func startTrip() {
        guard selectedSpeciesID != nil else { return }
        if needsLocationExplanation {
            showLocationExplanation = true
            return
        }
        performStartTrip()
    }

    /// 説明シートで「許可して開始」を選んだ場合。OS の許可を求めてから開始する。
    /// 許可ダイアログの応答は待たずに開始し、座標は許可が下り次第
    /// `WatchLocationProvider` が取得して後追いで保存する。
    func confirmLocationExplanation() {
        markLocationExplained()
        showLocationExplanation = false
        locationProvider.requestAuthorization()
        performStartTrip()
    }

    /// 説明シートで「許可しないで開始」を選んだ場合。許可は求めず、
    /// 座標なしで開始する（拒否でも全機能が使える、という決定どおり）。
    func startWithoutLocation() {
        markLocationExplained()
        showLocationExplanation = false
        performStartTrip()
    }

    /// 説明シートが閉じられた（下スワイプ等）場合。開始は保留のまま W1 に留まる。
    func cancelLocationExplanation() {
        showLocationExplanation = false
    }

    /// 説明シートを出すべきか: 許可が未決定で、まだ説明を出していない初回のみ。
    private var needsLocationExplanation: Bool {
        locationProvider.authorization == .notDetermined
            && !UserDefaults.standard.bool(forKey: "watch.locationExplained")
    }

    private func markLocationExplained() {
        UserDefaults.standard.set(true, forKey: "watch.locationExplained")
    }

    /// 実際の開始処理。種別は「選択フィールドの kind（あれば）→ 無ければ
    /// 前回使った種別を引き継ぐ（初回のみ船。レビュー 中-2）」で決める。
    /// 事後の変更は iPhone 履歴詳細でのフィールド付け替えに追随する（項目27）。
    private func performStartTrip() {
        guard let speciesID = selectedSpeciesID else { return }
        UserDefaults.standard.set(limitValue, forKey: "watch.lastLimitValue")
        // 選択中フィールド（削除済みでないものだけを開始に使う）。
        var selectedField: Field?
        if let fieldID = selectedFieldID,
           let field = try? repository.field(id: fieldID),
           !field.isLogicallyDeleted {
            selectedField = field
        }
        let kind = selectedField?.kind
            ?? TripStartDefaults.defaultKind(lastUsed: lastUsedKind())
        do {
            let newTrip = try repository.startTrip(
                kind: kind,
                keepLimit: KeepLimitPresentation.tripLimit(
                    startRow: limitRowPresentation,
                    tripEnabled: limitEnabled,
                    value: limitValue
                ),
                currentSpeciesID: speciesID,
                fieldID: selectedField?.id
            )
            trip = newTrip
            // 適用プランを開始時点で固定する（釣行中の変更は次回から。§3.3）。
            tripPlan = currentPlan
            saveTripPlan(tripPlan, for: newTrip.id)
            hits = []
            currentSpeciesID = speciesID
            saveLastUsedSpecies(speciesID)
            if let field = selectedField {
                saveLastUsedField(field.id)
            }
            // フィールドの kind があればそれが kind になっているため、
            // そのまま前回種別として保存される（従来経路でも保存は同じ）。
            saveLastUsedKind(kind)
            rebuildNameCache()
            screen = .counter
            // 開始直後からコンプリケーションを開始した釣行の値にする
            // （重大-1 対応: 従来は最初の +1 まで前回釣行の値を出し続けた）。
            ComplicationSnapshotWriter.refresh(repository: repository)
            captureStartLocation(for: newTrip.id)
            // 釣行中は位置の継続更新を回し、最新 fix を +1 へ付ける
            // （タップごとのGPS記録。電池配慮の設定はプロバイダ側）。
            locationProvider.startContinuousUpdates()
        } catch {
            // 開始できない場合は W1 に留まる（現場では再タップが最速の復旧）。
        }
    }

    /// 開始時の GPS 座標を1回取得し、取れたら Trip へ後追い保存する（M7b）。
    ///
    /// 開始はブロックしない。許可が無い・取得に失敗した場合は座標なしの
    /// まま釣行を続ける。座標は端末内のみに保存され、共有画像・CSV には
    /// 含まれない（プライバシーポリシー草案どおり）。
    /// GPS取得の試行記録（項目30レビュー中-1: 再試行に上限と
    /// クールダウンを持たせ、「永遠に取れない」条件で腕を上げるたびに
    /// 取得が走り続けないようにする）。アプリ再起動でリセットされる
    /// 内存管理で足りる（上限はセッション単位の暴走防止が目的）。
    private var locationAttemptTripID: UUID?
    private var locationAttemptCount = 0
    private var lastLocationAttemptAt: Date?
    /// 1釣行あたりの取得試行の上限（開始時の1回を含む）。
    private static let maxLocationAttemptsPerTrip = 6
    /// 再試行の最小間隔（秒）。
    private static let locationRetryCooldown: TimeInterval = 180

    private func noteLocationAttempt(tripID: UUID) {
        if locationAttemptTripID != tripID {
            locationAttemptTripID = tripID
            locationAttemptCount = 0
        }
        locationAttemptCount += 1
        lastLocationAttemptAt = Date()
    }

    private func captureStartLocation(for tripID: UUID) {
        noteLocationAttempt(tripID: tripID)
        locationProvider.requestSingleFix { [weak self] coordinate in
            guard let self, let coordinate else { return }
            // 夜間モード「自動」の日没連動用に、最後に判明した座標として保持する。
            NightMode.recordLastKnownCoordinate(coordinate)
            self.refreshNight()
            _ = try? self.repository.updateTripCoordinates(
                tripID: tripID,
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )
            if self.trip?.id == tripID {
                self.trip = try? self.repository.trip(id: tripID)
            }
        }
    }

    /// 座標がまだ無い進行中釣行に対して、取得を再試行する（項目30）。
    ///
    /// 背景: 取得は開始直後の1回（最大20秒）だけだった。開始直後に
    /// 手首を下ろすと watchOS がアプリをサスペンドし、20秒の窓が
    /// 実質動かないまま終わって取り逃す経路があった（ビルド111の修正後も
    /// 実釣で再発）。画面がアクティブに戻るたび（＝腕を上げるたび）に
    /// 再挑戦することで、釣行中のどこかで取れる確率を上げる。
    ///
    /// 暴走防止（レビュー中-1）:
    /// - 許可が未決定の間は再試行しない（許可ダイアログの提示は開始時の
    ///   説明フローに委ね、復帰のたびにダイアログが出る経路を作らない）。
    ///   拒否済みも同様に対象外。
    /// - 試行は1釣行あたり上限回数まで＋クールダウン間隔を空ける。
    ///   正確な位置情報OFF・屋内など「永遠に取れない」条件で電池を
    ///   使い続けないため。
    func captureLocationIfNeeded() {
        guard let trip, trip.state == .active,
              trip.latitude == nil, trip.longitude == nil else { return }
        guard !locationProvider.isCaptureInFlight else { return }
        guard locationProvider.authorization == .authorized else { return }
        if locationAttemptTripID == trip.id {
            guard locationAttemptCount < Self.maxLocationAttemptsPerTrip else { return }
            if let lastLocationAttemptAt,
               Date().timeIntervalSince(lastLocationAttemptAt) < Self.locationRetryCooldown {
                return
            }
        }
        captureStartLocation(for: trip.id)
    }

    // MARK: - W1B / W3: 魚種の選択・切替（振動はさせない）

    func chooseSpecies(_ id: UUID) {
        switch screen {
        case .startSpecies:
            selectedSpeciesID = id
            screen = .start
        case .switchSpecies:
            guard let trip else {
                screen = .counter
                return
            }
            _ = try? repository.setCurrentSpecies(tripID: trip.id, speciesID: id)
            reloadTripData()
            screen = .counter
        default:
            break
        }
    }

    // MARK: - W1C: フィールドの選択（振動はさせない）

    /// フィールドリストで選ぶ（chooseSpecies の startSelection と同じ作り）。
    /// 実際の「前回使用」保存は開始時（performStartTrip）に行う。
    func chooseField(_ id: UUID) {
        guard screen == .startField else { return }
        selectedFieldID = id
        screen = .start
    }

    // MARK: - プラン制限（W3 の魚種ロック）

    /// 釣行の本命魚種（開始魚種）。フリーの魚種制限の基準になる。
    var favoriteSpeciesID: UUID? {
        FeatureGate.favoriteSpeciesID(hits: hits, currentSpeciesID: currentSpeciesID)
    }

    /// その魚種がこの釣行ではプランでロックされるか。
    ///
    /// 判定は釣行開始時のプラン（`tripPlan`）で行う。フリーは本命1種のみ
    /// 使える。2種目が釣れた場合の記録は iPhone 詳細での付け替えで扱う
    /// （要件のフリー境界）ため、ここでは「選べない」だけを表現する。
    func isSpeciesLocked(_ speciesID: UUID) -> Bool {
        !FeatureGate.isSpeciesUsable(
            plan: tripPlan, speciesID: speciesID, favoriteSpeciesID: favoriteSpeciesID)
    }

    // MARK: - W2: カウント操作

    /// +1 の瞬間にヒットへ付ける座標（タップごとのGPS記録）。
    ///
    /// プロバイダが保持する最新 fix のスナップショットを同期的に読むだけ
    /// で、GPS 取得は一切待たない。fix が無い／古い／精度不足なら nil
    /// （＝座標なしでヒットを記録する。失敗にはしない）。
    private func currentHitCoordinate() -> GeoCoordinate? {
        HitCoordinateCapture.coordinateToAttach(
            fix: locationProvider.latestFix, at: Date())
    }

    /// +1（ネットイン／船に上がった瞬間に押す。上がった数だけを数える）。
    ///
    /// 振動の振り分け:
    /// - 上限に新たに到達 → 最も強い振動＋W5 アラート
    /// - 魚種ごとの10匹節目 → 強い振動＋一瞬表示
    /// - それ以外 → 通常の登録振動
    func addOne() {
        guard let trip, let speciesID = currentSpeciesID else { return }
        let statusBefore = limitStatus
        do {
            _ = try repository.addHit(
                tripID: trip.id, speciesID: speciesID, origin: .watch,
                coordinate: currentHitCoordinate())
        } catch {
            return
        }
        reloadTripData()
        if hasLimit && limitStatus == .reached && statusBefore != .reached {
            Haptics.limitReached()
            showLimitAlert = true
        } else if Milestone.isMilestone(speciesCount: currentCount) {
            Haptics.milestone()
            flash("\(name(for: speciesID)) \(currentCount)匹 到達！")
        } else {
            Haptics.countRegistered()
        }
    }

    /// Undo: 最後の有効 Hit を取り消す。振動はさせない。
    ///
    /// かつては減った魚種名を一瞬表示していた（要件定義の決定）が、
    /// 「戻すとメッセージ出るけどいらない」という実機フィードバック
    /// （2026-12-11 項目6）を受けて表示を廃止した。節目（10匹到達）の
    /// 一瞬表示は対象外で従来どおり出す。
    func undo() {
        guard let trip else { return }
        do {
            if try repository.undoLastHit(tripID: trip.id) != nil {
                reloadTripData()
            }
        } catch {
            // 取り消すものがない場合は何もしない。
        }
    }

    /// リリースとして +1: その場で放流した魚を数える操作。
    ///
    /// 現在魚種の Hit を `isKept = false` で追加する。総数は +1 されるが
    /// キープ数は増えない（上限到達の分岐は入らない）。常時表示の
    /// リリースボタンの動作（2026-12-12 仕様変更で、旧「直近のキープ中
    /// Hit をリリースに切り替える」操作から一本化した）。
    ///
    /// 振動は +1 系に合わせる: 通常は登録振動、魚種ごとの10匹節目に
    /// 達したら節目振動＋一瞬表示（`addOne` と同じ判定）。
    func addRelease() {
        guard let trip, let speciesID = currentSpeciesID else { return }
        do {
            _ = try repository.addHit(
                tripID: trip.id, speciesID: speciesID, isKept: false, origin: .watch,
                coordinate: currentHitCoordinate())
        } catch {
            return
        }
        reloadTripData()
        if Milestone.isMilestone(speciesCount: currentCount) {
            Haptics.milestone()
            flash("\(name(for: speciesID)) \(currentCount)匹 到達！")
        } else {
            Haptics.countRegistered()
        }
    }

    // MARK: - W5: 上限アラート

    /// 「カウントをつづける」: アラートを閉じて W2 に戻る。
    /// 到達判定は「未到達→到達への遷移」で発火するため、到達したまま
    /// カウントを続けても再表示はしない。再表示され得るのは、Undo で
    /// キープ数が上限未満に戻り、そこから再び到達したときだけ
    /// （Watch でキープ数を減らす手段は Undo のみ。リリースは +1 として
    /// 総数だけを増やし、キープ数は減らさない）。
    func dismissLimitAlert() {
        showLimitAlert = false
    }

    /// 「釣行を終了する」: アラートを閉じて W4 へ。
    func finishFromLimitAlert() {
        showLimitAlert = false
        screen = .finish
    }

    // MARK: - W4: 終了

    /// 終了を確定する。振動はさせない。
    /// 次回の W1 の本命は、今回最後に使った魚種を引き継ぐ（前回記憶の原則）。
    /// 確定直後はサマリー（W4B）を出し、「完了」で W1 に戻る
    /// （2026-12-12 実機フィードバック項目17）。
    func confirmFinish() {
        guard let trip else { return }
        // サマリー表示用に、状態をクリアする前の合計と内訳を控える。
        let summary = (total: totalCount, rows: breakdown)
        _ = try? repository.finishTrip(tripID: trip.id)
        // 釣行が終われば位置の継続更新も止める（電池配慮: 回すのは釣行中のみ）。
        locationProvider.stopContinuousUpdates()
        clearTripPlan(for: trip.id)
        if let speciesID = currentSpeciesID {
            saveLastUsedSpecies(speciesID)
        }
        self.trip = nil
        hits = []
        currentSpeciesID = nil
        showLimitAlert = false
        flashMessage = nil
        selectedSpeciesID = lastUsedSpeciesID() ?? orderedCandidates.first?.id
        reloadFields()
        resolveSelectedField()
        // 次回の W1 は、前回の釣行だけの編集を持ち越さず配信設定の初期値で開く。
        applyStartDefaults(force: true)
        finishSummary = summary
        screen = .finishSummary
        // 終了後はコンプリケーションが「直近の釣行」表示へ切り替わる。
        ComplicationSnapshotWriter.refresh(repository: repository)
    }

    /// サマリー（W4B）を閉じて W1 へ戻る。
    func closeFinishSummary() {
        finishSummary = nil
        screen = .start
    }

    // MARK: - 内部

    private func flash(_ message: String) {
        flashMessage = message
        flashToken += 1
        let token = flashToken
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, self.flashToken == token else { return }
            self.flashMessage = nil
        }
    }

    private func lastUsedSpeciesID() -> UUID? {
        UserDefaults.standard.string(forKey: "watch.lastSpeciesID").flatMap(UUID.init(uuidString:))
    }

    private func saveLastUsedSpecies(_ id: UUID) {
        UserDefaults.standard.set(id.uuidString, forKey: "watch.lastSpeciesID")
    }

    private func lastUsedFieldID() -> UUID? {
        UserDefaults.standard.string(forKey: "watch.lastFieldID").flatMap(UUID.init(uuidString:))
    }

    private func saveLastUsedField(_ id: UUID) {
        UserDefaults.standard.set(id.uuidString, forKey: "watch.lastFieldID")
    }

    private func lastUsedKind() -> TripKind? {
        UserDefaults.standard.string(forKey: "watch.lastTripKind")
            .flatMap(TripKind.init(rawValue:))
    }

    private func saveLastUsedKind(_ kind: TripKind) {
        UserDefaults.standard.set(kind.rawValue, forKey: "watch.lastTripKind")
    }
}

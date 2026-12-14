#if DEBUG
import Foundation
import FishingCore

/// UI テスト専用のシード経路（DEBUG ビルドのみに含まれる）。
///
/// 起動引数 `-UITestSeed <mode>` があるときだけ、シミュレータでの画面確認用に
/// サンプルデータを投入する。通常起動（引数なし）では何もせず、
/// Release ビルドにはコード自体が含まれないため本番の挙動に影響しない。
///
/// モード:
/// - `watchStart`: Watch 用。魚種プリセットのみ・設定未受信（上限行なしの W1／基本フロー用）
/// - `watchStartLimit`: Watch 用。魚種プリセット＋上限設定 ON の配信（上限行ありの W1）
/// - `watchStartMax`: Watch 用。魚種プリセット＋フィールド候補あり＋上限設定 ON の
///   配信（W1 の縦要素が最大になる最悪条件。小さい Watch でのレイアウト溢れ確認用）
/// - `watchActive`: Watch 用。プリセット＋進行中の釣行（サワラ5＋アジ3、現在魚種はサワラ）
/// - `watchActiveNight`: `watchActive` ＋夜間モードを端末ローカル設定で ON にする
/// - `watchLimit`: Watch 用。プリセット＋進行中の釣行（サワラ5＋アジ3、キープ上限9匹）。
///   あと1匹で上限到達するため、動画撮影で +1 を1回押すだけで W5 が撮れる
/// - `phoneDemo`: iPhone 用。プリセット＋終了済み釣行4件＋進行中の釣行1件＋場所
///
/// 冪等性: 投入前に既存の釣行を全て論理削除してから入れ直すため、
/// 同じシミュレータで何度起動しても同じ状態になる。魚種プリセットは
/// リポジトリ側の同名チェックで冪等なため、投入し直すだけでよい。
enum UITestSeed {

    static func applyIfNeeded(repository: TripRepository) {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-UITestSeed"),
              index + 1 < arguments.count else {
            return
        }
        let mode = arguments[index + 1]
        do {
            try resetTrips(repository: repository)
            switch mode {
            case "watchStart":
                try seedWatchStart(repository: repository)
            case "watchStartLimit":
                try seedWatchStart(repository: repository, limitEnabled: true)
            case "watchStartMax":
                try seedWatchStartMax(repository: repository)
            case "watchActive":
                try seedWatchActive(repository: repository, night: false)
            case "watchActiveNight":
                try seedWatchActive(repository: repository, night: true)
            case "watchLimit":
                try seedWatchActive(repository: repository, night: false, keepLimit: 9)
            case "phoneDemo":
                try seedPhoneDemo(repository: repository)
            default:
                break
            }
        } catch {
            // シードに失敗してもアプリ自体は起動させる（空の状態で画面確認はできる）。
            // 失敗内容は CI のログで追えるよう標準エラーへ残す。
            FileHandle.standardError.write(
                Data("UITestSeed failed (\(mode)): \(error)\n".utf8)
            )
        }
    }

    // MARK: - 共通

    /// 既存の釣行を全て論理削除する（読み取り系は全て論理削除済みを除外するため、
    /// これで「空の状態」に戻る）。魚種はプリセット投入が同名冪等なので触らない。
    private static func resetTrips(repository: TripRepository) throws {
        for trip in try repository.allTrips(includeDeleted: true)
        where !trip.isLogicallyDeleted {
            _ = try repository.deleteTrip(tripID: trip.id)
        }
    }

    /// デモ用の魚種を用意する。プリセット（アジ・マダイ・アオリイカ）を
    /// 投入したうえで、撮影・テストで使う魚種はカスタム魚種として追加する
    /// （プリセット3種化に伴い、サワラ等はプリセットに含まれなくなった）。
    private static func seedPresets(repository: TripRepository) throws -> [String: Species] {
        _ = try repository.seedSpeciesPresets(
            SpeciesPresets.japan,
            regionPresetID: SpeciesPresets.japanRegionID
        )
        for name in ["サワラ", "メバル", "トラウト", "タイ", "ブリ"] {
            _ = try repository.addSpecies(name: name)
        }
        let candidates = try repository.speciesCandidates()
        return Dictionary(uniqueKeysWithValues: candidates.map { ($0.name, $0) })
    }

    // MARK: - Watch

    private static func seedWatchStart(repository: TripRepository, limitEnabled: Bool = false) throws {
        _ = try seedPresets(repository: repository)
        // 初回の位置情報説明シートで基本フローが止まらないよう、説明済みにする。
        UserDefaults.standard.set(true, forKey: "watch.locationExplained")
        // 撮影条件を決定的にするため、昼パレットで固定する
        // （自動判定のままだと実行環境の時刻・タイムゾーンで夜間表示になる）。
        UserDefaults.standard.set(
            NightModeSetting.off.rawValue,
            forKey: NightMode.userDefaultsKey
        )
        // 前の UI テストの配信値を持ち越さない。初期状態は設定未受信、
        // ON 撮影だけ iPhone 設定 ON 相当の配信値を置く。プランも未受信に戻す。
        UserDefaults.standard.removeObject(forKey: DeliveredEntitlement.userDefaultsKey)
        if limitEnabled {
            storeDeliveredSettings(keepLimitEnabled: true)
        } else {
            UserDefaults.standard.removeObject(forKey: AppSettingsKeys.delivered)
        }
    }

    /// W1 の最悪条件シード: フィールド候補あり＋上限行 ON。
    /// フィールドプリセットの投入は iPhone 側の初回処理（AppModel）が担うため、
    /// Watch 単体の撮影ではここで明示的に投入する。
    private static func seedWatchStartMax(repository: TripRepository) throws {
        try seedWatchStart(repository: repository, limitEnabled: true)
        _ = try repository.seedFieldPresets()
    }

    private static func storeDeliveredSettings(keepLimitEnabled: Bool) {
        let settings = AppSettings(
            keepLimitDefaultEnabled: keepLimitEnabled,
            keepLimitDefaultValue: 10,
            nightMode: .off,
            speciesSortMode: .frequency
        )
        if let data = settings.encodedData() {
            DeliveredSettings.store(data)
        }
    }

    private static func seedWatchActive(
        repository: TripRepository,
        night: Bool,
        keepLimit: Int? = nil
    ) throws {
        let species = try seedPresets(repository: repository)
        UserDefaults.standard.set(true, forKey: "watch.locationExplained")
        // 夜間モードは端末ローカル設定で決定的に切り替える（自動判定の時刻依存を排除）。
        UserDefaults.standard.set(
            (night ? NightModeSetting.on : NightModeSetting.off).rawValue,
            forKey: NightMode.userDefaultsKey
        )
        UserDefaults.standard.removeObject(forKey: DeliveredEntitlement.userDefaultsKey)
        if keepLimit != nil {
            // 上限ありで開始済みの釣行は、途中で設定 OFF になっても
            // 保存済み上限で W2/W5 が動き続けることを撮影・動画でも通す。
            storeDeliveredSettings(keepLimitEnabled: false)
        } else {
            UserDefaults.standard.removeObject(forKey: AppSettingsKeys.delivered)
        }
        guard let sawara = species["サワラ"], let aji = species["アジ"] else { return }

        let now = Date()
        let trip = try repository.startTrip(
            kind: .boat,
            keepLimit: keepLimit,
            startedAt: now.addingTimeInterval(-2 * 3600),
            currentSpeciesID: sawara.id
        )
        for i in 0..<5 {
            _ = try repository.addHit(
                tripID: trip.id,
                speciesID: sawara.id,
                caughtAt: now.addingTimeInterval(-7000 + Double(i) * 240),
                origin: .watch
            )
        }
        for i in 0..<3 {
            _ = try repository.addHit(
                tripID: trip.id,
                speciesID: aji.id,
                caughtAt: now.addingTimeInterval(-5400 + Double(i) * 240),
                origin: .watch
            )
        }
        // 主表示はサワラ（5匹）に戻しておく。合計は8匹。
        _ = try repository.setCurrentSpecies(tripID: trip.id, speciesID: sawara.id)
    }

    // MARK: - iPhone

    private static func seedPhoneDemo(repository: TripRepository) throws {
        // 潮汐グラフの表示確認用: 種データの釣行には GPS 座標も潮汐
        // スナップショットも無いため、観測局のフォールバック
        // （前回使用の観測局。TideService.lastStationDefaultsKey と同値）に
        // 横浜（QS）を入れておき、詳細で潮データが読み込めるようにする。
        UserDefaults.standard.set("QS", forKey: "tide.lastStationID")
        let species = try seedPresets(repository: repository)
        guard let sawara = species["サワラ"],
              let aji = species["アジ"],
              let mebaru = species["メバル"],
              let trout = species["トラウト"],
              let tai = species["タイ"],
              let buri = species["ブリ"] else { return }

        let tokyoBay = try findOrCreatePlace(repository: repository, name: "東京湾")
        let pond = try findOrCreatePlace(repository: repository, name: "管理釣り場")

        // 3日前: 船・東京湾・サワラ7匹（サイズつき）
        try seedFinishedTrip(
            repository: repository,
            kind: .boat,
            placeID: tokyoBay.id,
            startedAt: daysAgo(3, hour: 6, minute: 30),
            durationHours: 5,
            catches: [
                (sawara, 7, [62.0, 58.5, 71.0, 55.0, 66.5, 60.0, 57.5]),
            ]
        )
        // 7日前: 管理釣り場・トラウト12匹
        try seedFinishedTrip(
            repository: repository,
            kind: .pond,
            placeID: pond.id,
            startedAt: daysAgo(7, hour: 9, minute: 0),
            durationHours: 4,
            catches: [(trout, 12, [])]
        )
        // 14日前: 堤防・アジ9匹＋メバル4匹
        try seedFinishedTrip(
            repository: repository,
            kind: .shore,
            placeID: nil,
            startedAt: daysAgo(14, hour: 5, minute: 30),
            durationHours: 3,
            catches: [(aji, 9, []), (mebaru, 4, [])]
        )
        // 35日前: 船・東京湾・タイ3匹＋ブリ2匹
        try seedFinishedTrip(
            repository: repository,
            kind: .boat,
            placeID: tokyoBay.id,
            startedAt: daysAgo(35, hour: 6, minute: 0),
            durationHours: 6,
            catches: [(tai, 3, []), (buri, 2, [])]
        )

        // 進行中: 1時間前に開始、サワラ4匹（ホームのミラー表示用）
        let now = Date()
        let active = try repository.startTrip(
            kind: .boat,
            startedAt: now.addingTimeInterval(-3600),
            currentSpeciesID: sawara.id
        )
        _ = try repository.assignPlace(placeID: tokyoBay.id, toTrip: active.id)
        for i in 0..<4 {
            _ = try repository.addHit(
                tripID: active.id,
                speciesID: sawara.id,
                caughtAt: now.addingTimeInterval(-3000 + Double(i) * 420),
                origin: .phone
            )
        }
    }

    private static func seedFinishedTrip(
        repository: TripRepository,
        kind: TripKind,
        placeID: UUID?,
        startedAt: Date,
        durationHours: Double,
        catches: [(species: Species, count: Int, sizes: [Double])]
    ) throws {
        let trip = try repository.startTrip(
            kind: kind,
            startedAt: startedAt,
            currentSpeciesID: catches.first?.species.id
        )
        if let placeID {
            _ = try repository.assignPlace(placeID: placeID, toTrip: trip.id)
        }
        var offset: TimeInterval = 600
        for entry in catches {
            for i in 0..<entry.count {
                _ = try repository.addHit(
                    tripID: trip.id,
                    speciesID: entry.species.id,
                    caughtAt: startedAt.addingTimeInterval(offset),
                    sizeCm: i < entry.sizes.count ? entry.sizes[i] : nil,
                    origin: .phone
                )
                offset += 900
            }
        }
        _ = try repository.finishTrip(
            tripID: trip.id,
            endedAt: startedAt.addingTimeInterval(durationHours * 3600)
        )
    }

    private static func findOrCreatePlace(
        repository: TripRepository,
        name: String
    ) throws -> Place {
        if let existing = try repository.places().first(where: { $0.name == name }) {
            return existing
        }
        return try repository.createPlace(name: name)
    }

    private static func daysAgo(_ days: Int, hour: Int, minute: Int) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let day = calendar.date(byAdding: .day, value: -days, to: today) ?? today
        return calendar.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: day
        ) ?? day
    }
}
#endif

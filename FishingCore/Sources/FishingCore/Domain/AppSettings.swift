import Foundation

/// 夜間モードの設定値（アプリ設定の配信に使う値型）。
///
/// アプリ側の `NightModeSetting`（Shared/NightMode.swift）と rawValue を揃え、
/// 相互変換できるようにしている。配信データの形式として安定させるため、
/// アプリ側の enum とは独立にここで定義する。
public enum NightModePreference: String, Codable, Sendable, CaseIterable {
    case auto
    case on
    case off
}

/// iPhone → Watch へ配信するアプリ設定（フェーズA残作業・レビュー 中-1 対応）。
///
/// 配信経路は WatchConnectivity の applicationContext（`AppSettingsChannel`）。
/// 対象は「iPhone で変えたら Watch の開始画面・表示に効くべき」ものだけ:
/// - キープ上限（ON/OFF と値）: ON の場合だけ Watch の W1 に上限行を表示し、その初期値になる
/// - 夜間モード: Watch の表示判定に使う
/// - 魚種リストの並び順: Watch の魚種リスト（W1B / W3）の並びに使う
///
/// サイズ単位は iPhone 側の表示・入力だけの話なので含めない。
public struct AppSettings: Codable, Equatable, Sendable {
    /// iPhone 設定のキープ上限アラート ON/OFF（既定は OFF）。
    /// 2026-12-10 の変更により、ON の場合だけ Watch W1 に上限行を表示する。
    public var keepLimitDefaultEnabled: Bool
    /// キープ上限の既定値（匹）。範囲は `TripStartDefaults` 側で 1...999 に丸める。
    public var keepLimitDefaultValue: Int
    /// 夜間モード（自動／ON／OFF）。
    public var nightMode: NightModePreference
    /// 魚種リストの並び順。
    public var speciesSortMode: SpeciesSortMode

    public init(
        keepLimitDefaultEnabled: Bool = false,
        keepLimitDefaultValue: Int = 10,
        nightMode: NightModePreference = .auto,
        speciesSortMode: SpeciesSortMode = .frequency
    ) {
        self.keepLimitDefaultEnabled = keepLimitDefaultEnabled
        self.keepLimitDefaultValue = keepLimitDefaultValue
        self.nightMode = nightMode
        self.speciesSortMode = speciesSortMode
    }

    /// 未設定時の既定（設定画面の初期表示と一致させる）。
    public static let defaults = AppSettings()

    /// 配信ペイロードへのエンコード。失敗時は nil。
    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// 配信ペイロードからのデコード。形式が合わなければ nil
    /// （受信側は「配信なし」としてローカル値にフォールバックする）。
    public static func decoded(from data: Data) -> AppSettings? {
        try? JSONDecoder().decode(AppSettings.self, from: data)
    }
}

/// 釣行開始時の既定値の解決（純関数群）。
///
/// Watch の W1 の初期状態は「配信された設定を優先し、無ければ端末ローカルの
/// 前回値にフォールバックする」（フェーズA残作業の決定）。その優先順位を
/// ここに集約し、テストで固定する。
public enum TripStartDefaults {

    /// 開始時の種別の既定。前回使った種別を引き継ぎ、初回のみ船（レビュー 中-2）。
    public static func defaultKind(lastUsed: TripKind?) -> TripKind {
        lastUsed ?? .boat
    }

    /// W1 のキープ上限の初期状態（ON/OFF と値）。
    ///
    /// - 配信された設定がある場合: その ON/OFF と値を使う
    /// - 無い場合: ON/OFF は毎回 OFF 既定（要件の決定）に戻し、
    ///   値だけ前回使った値を復元する（従来の Watch ローカル挙動）
    ///
    /// 値はどちらの経路でも 1...999 に丸める（壊れた配信データでも
    /// ステッパーの前提範囲から外れないようにするため）。
    public static func initialLimit(
        delivered: AppSettings?,
        lastUsedValue: Int?
    ) -> (enabled: Bool, value: Int) {
        if let delivered {
            return (
                enabled: delivered.keepLimitDefaultEnabled,
                value: clampedLimit(delivered.keepLimitDefaultValue)
            )
        }
        return (enabled: false, value: clampedLimit(lastUsedValue ?? 10))
    }

    /// 魚種リストの並び順。配信があれば配信、無ければ頻度順（従来の既定）。
    public static func sortMode(delivered: AppSettings?) -> SpeciesSortMode {
        delivered?.speciesSortMode ?? .frequency
    }

    /// 実効設定の解決: 配信があれば配信、無ければローカル既定。
    public static func effectiveSettings(
        delivered: AppSettings?,
        local: AppSettings
    ) -> AppSettings {
        delivered ?? local
    }

    private static func clampedLimit(_ value: Int) -> Int {
        min(999, max(1, value))
    }
}

/// Watch W1 におけるキープ上限行の表示状態。
///
/// 機能そのものを表示するかと、その釣行で上限を使うか
/// （`WatchSessionModel.limitEnabled`）を分けるための型。設定 ON で行が出た後、
/// その釣行だけ OFF にしても、この状態は変わらないため行は消えない。
public enum KeepLimitStartRowPresentation: Equatable, Sendable {
    /// 設定未受信または OFF。W1 に上限行もロック表示も出さない。
    case hidden
    /// 設定 ON かつ利用可能プラン。匹数と釣行ごとの ON/OFF を操作できる。
    case editable
    /// 設定 ON だがフリー。行はロック表示し、上限付きでは開始できない。
    case locked
}

/// キープ上限 UI の表示・開始規則（2026-12-10 のユーザー指示）。
///
/// W1 は iPhone 設定を入口にし、W2 以降は開始時に Trip へ保存された
/// `keepLimit` だけを見る。これにより、進行中の釣行は途中の設定変更に
/// 影響されず、上限なし釣行には上限 UI が一切出ない。
public enum KeepLimitPresentation {

    /// W1 の上限行の表示状態。設定未受信・OFF ではプランによらず隠す。
    public static func startRow(
        delivered: AppSettings?,
        plan: SubscriptionPlan
    ) -> KeepLimitStartRowPresentation {
        guard delivered?.keepLimitDefaultEnabled == true else { return .hidden }
        return FeatureGate.canUseKeepLimit(plan: plan) ? .editable : .locked
    }

    /// 開始する Trip に保存する上限。表示中かつ操作可能で、その釣行も
    /// ON の場合だけ値を返す（隠れている／ロック中の古い入力状態を無視する）。
    public static func tripLimit(
        startRow: KeepLimitStartRowPresentation,
        tripEnabled: Bool,
        value: Int
    ) -> Int? {
        guard startRow == .editable, tripEnabled else { return nil }
        return min(999, max(1, value))
    }

    /// W2 に上限ラベル・進捗・リリース・W5 を出してよいか。
    /// 判定材料は現在の設定ではなく、その Trip に保存された上限だけ。
    public static func showsCounterLimitUI(tripKeepLimit: Int?) -> Bool {
        tripKeepLimit != nil
    }
}

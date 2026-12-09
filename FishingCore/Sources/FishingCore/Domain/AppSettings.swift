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
/// - キープ上限の既定値（ON/OFF と値）: Watch の W1 の初期値になる
/// - 夜間モード: Watch の表示判定に使う
/// - 魚種リストの並び順: Watch の魚種リスト（W1B / W3）の並びに使う
///
/// サイズ単位は iPhone 側の表示・入力だけの話なので含めない。
public struct AppSettings: Codable, Equatable, Sendable {
    /// キープ上限アラートの既定 ON/OFF（既定は OFF。要件の決定）。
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

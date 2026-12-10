import Foundation
import FishingCore

/// iPhone から配信されたプラン判定結果の受け皿（Watch 側）。
///
/// 配信は WatchConnectivity の applicationContext 経由で届き（判定は
/// iPhone の SubscriptionManager が行い、AppModel が中継する）、
/// ここへ保存する。Watch の各所（W1 の上限、W3 の魚種制限、夜間判定）は
/// この値を読んで機能制限を適用する（`DeliveredSettings` と同じ流儀）。
///
/// 未受信の場合の扱い: Watch 単体ではプランを判定できないため、
/// 制限なし（pro 相当）にフォールバックする。魚種マスタ自体が iPhone
/// からの同期で届く以上、釣行を始められる時点で iPhone は一度は
/// 起動されており、その起動時に判定結果も送られている前提に立つ。
/// 現場で「買っていない機能が使えてしまう」より「買った機能が
/// 届かず使えない」方が事故として重い、という判断でもある。
enum DeliveredEntitlement {

    static let userDefaultsKey = "entitlement.delivered"

    /// 現在保持している判定結果。未受信なら nil。
    static var current: EntitlementState? {
        UserDefaults.standard.data(forKey: userDefaultsKey)
            .flatMap { EntitlementState.decoded(from: $0) }
    }

    /// 制限判定に使う有効プラン。未受信なら制限なし（.pro）。
    static var currentPlan: SubscriptionPlan {
        current?.plan ?? .pro
    }

    /// 受信した配信ペイロードを保存する。デコードできないデータは
    /// 「配信なし」と同じ扱いにし、既存の保持値も消す
    /// （壊れた値を握り続けてフォールバックが効かなくなるのを防ぐ）。
    static func store(_ data: Data) {
        if EntitlementState.decoded(from: data) != nil {
            UserDefaults.standard.set(data, forKey: userDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: userDefaultsKey)
        }
    }
}

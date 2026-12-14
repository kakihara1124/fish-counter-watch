import Foundation

/// サブスクリプションのプラン（技術設計書 §5.1）。
///
/// 初月解放中のプロは「プランとしては pro、由来は introUnlock」として
/// `EntitlementState.source` で区別する（§5.3 の出力: free / standard /
/// pro / proIntro は、本型＋由来の組み合わせで表す）。
public enum SubscriptionPlan: String, Codable, Sendable, CaseIterable {
    case free
    case standard
    case pro

    /// プランの序列（大きいほど上位）。購入解決で「最も上位の有効な購入」を
    /// 選ぶために使う。
    public var rank: Int {
        switch self {
        case .free: return 0
        case .standard: return 1
        case .pro: return 2
        }
    }
}

/// 有効プランの由来（技術設計書 §5.3）。
public enum EntitlementSource: String, Codable, Sendable {
    /// App Store で購入済みのサブスクリプション。
    case purchase
    /// 初月プロ解放（課金登録なしのアプリ内管理。決定A）。
    case introUnlock
    /// どちらでもない（フリー）。
    case none
}

/// 有効プランの判定結果。iPhone の `EntitlementService` が一元的に判定し、
/// Watch へはこの結果だけを配信する（§5.3。Watch は StoreKit を叩かない）。
///
/// 配信ペイロードとして JSON 化されるため、全フィールドが Codable。
/// 形式が壊れたデータはデコードに失敗し、受信側は「配信なし」として
/// フォールバックする（`AppSettings` と同じ流儀）。
public struct EntitlementState: Codable, Equatable, Sendable {
    /// 有効プラン。
    public var plan: SubscriptionPlan
    /// プランの由来。
    public var source: EntitlementSource
    /// 初月解放の終了日時（由来が introUnlock のときのみ意味を持つ）。
    /// Watch 側は表示の目安にだけ使う。
    public var introEndsAt: Date?
    /// 購入済みサブスクリプションの次回更新（失効）日時の目安。
    public var purchaseExpiresAt: Date?

    public init(
        plan: SubscriptionPlan,
        source: EntitlementSource,
        introEndsAt: Date? = nil,
        purchaseExpiresAt: Date? = nil
    ) {
        self.plan = plan
        self.source = source
        self.introEndsAt = introEndsAt
        self.purchaseExpiresAt = purchaseExpiresAt
    }

    /// 未判定時の既定（フリー）。
    public static let free = EntitlementState(plan: .free, source: .none)

    /// 配信ペイロードへのエンコード。失敗時は nil。
    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// 配信ペイロードからのデコード。形式が合わなければ nil。
    public static func decoded(from data: Data) -> EntitlementState? {
        try? JSONDecoder().decode(EntitlementState.self, from: data)
    }
}

/// サブスクリプション商品の ID（技術設計書 §5.1）。
///
/// App Store Connect 側の商品登録と一致させること。2商品は同一
/// サブスクリプショングループに入れ、ファミリー共有は ON（要件決定）。
public enum SubscriptionProductID {
    public static let standard = "com.kakihara1124.fishcounterwatch.standard.yearly"
    public static let pro = "com.kakihara1124.fishcounterwatch.pro.yearly"

    public static let all: [String] = [standard, pro]

    /// 商品 ID からプランを引く。対象外の商品は nil。
    public static func plan(for productID: String) -> SubscriptionPlan? {
        switch productID {
        case standard: return .standard
        case pro: return .pro
        default: return nil
        }
    }
}

/// プラン変更の種別（同一サブスクリプショングループ内の切り替え）。
///
/// Apple の実挙動に合わせた分類で、購入後の案内文の出し分けに使う:
/// - アップグレードは即時反映され、旧プランの未経過分は日割り調整される
/// - ダウングレードは次回更新日から反映され、それまでは現在のプランが続く
public enum PlanChangeKind: String, Codable, Sendable, Equatable {
    /// 購入済みプランが無い状態からの新規購入。
    case newPurchase
    /// 上位プランへの変更（例: スタンダード→プロ）。
    case upgrade
    /// 下位プランへの変更（例: プロ→スタンダード）。
    case downgrade
    /// 購入済みプランと同じプラン（通常は画面側で購入導線を出さない）。
    case samePlan
}

/// 購入済みサブスクリプション1件（StoreKit の Transaction からアプリ側が
/// 抜き出した最小情報）。判定ロジックを StoreKit 非依存でテストできるよう、
/// 境界の型として切り出している。
public struct PurchasedSubscription: Equatable, Sendable {
    public var productID: String
    /// 失効日時。nil は「失効日なし」（通常のサブスクでは常に値がある）。
    public var expirationDate: Date?

    public init(productID: String, expirationDate: Date?) {
        self.productID = productID
        self.expirationDate = expirationDate
    }
}

/// プラン判定の一元化モジュール（技術設計書 §5.3）。
///
/// 入力は「購入済みサブスクリプション」と「初回起動日」だけ。
/// StoreKit の読み取りはアプリ側（iPhone）の責務で、本モジュールは
/// 純ロジックとして全分岐をテストで固定する。
public enum EntitlementService {

    /// 初月プロ解放の期間（日数）。firstLaunchDate から30日間（§5.2）。
    public static let introPeriodDays = 30

    /// 初月解放の終了日時。初回起動日が無ければ nil。
    public static func introEndsAt(firstLaunchDate: Date?) -> Date? {
        firstLaunchDate.map { $0.addingTimeInterval(TimeInterval(introPeriodDays * 24 * 3600)) }
    }

    /// 初月解放の期間内かどうか。終了日時の瞬間ちょうどは「期間外」
    /// （31日目に入ったらフリー、という §5.2 の記述に合わせる）。
    public static func isIntroActive(firstLaunchDate: Date?, now: Date) -> Bool {
        guard let ends = introEndsAt(firstLaunchDate: firstLaunchDate) else { return false }
        return now < ends
    }

    /// 購入済みサブスクリプション群から、現在有効な最も上位のプランを解決する。
    ///
    /// 失効済み（expirationDate が now 以前）のものは無効として除外する。
    /// 取り消し（返金）済みの除外は、Transaction 側の情報でアプリ側が
    /// 事前に弾く前提（本型には取り消し情報を持たせない）。
    public static func resolvePurchased(
        _ purchased: [PurchasedSubscription],
        now: Date
    ) -> PurchasedSubscription? {
        purchased
            .filter { SubscriptionProductID.plan(for: $0.productID) != nil }
            .filter { $0.expirationDate.map { $0 > now } ?? true }
            .max { lhs, rhs in
                let l = SubscriptionProductID.plan(for: lhs.productID)?.rank ?? -1
                let r = SubscriptionProductID.plan(for: rhs.productID)?.rank ?? -1
                return l < r
            }
    }

    /// プラン変更の種別を判定する（純関数）。
    ///
    /// 比較対象は「購入由来のプラン」同士であり、初月解放で有効に
    /// なっているプランは購入ではないので含めない（呼び出し側は
    /// 購入済みプランを渡すこと。解放中・未購入なら nil を渡し、
    /// 新規購入として扱われる）。
    /// フリー（rank 0）から有料プランへの購入も新規購入として扱う。
    public static func planChangeKind(
        from previousPurchasedPlan: SubscriptionPlan?,
        to newPlan: SubscriptionPlan
    ) -> PlanChangeKind {
        guard let previousPurchasedPlan, previousPurchasedPlan != .free else {
            return .newPurchase
        }
        if newPlan.rank > previousPurchasedPlan.rank {
            return .upgrade
        }
        if newPlan.rank < previousPurchasedPlan.rank {
            return .downgrade
        }
        return .samePlan
    }

    /// プランの表示名（購入案内文などに使う）。
    public static func planDisplayName(_ plan: SubscriptionPlan) -> String {
        switch plan {
        case .free: return "フリー"
        case .standard: return "スタンダード"
        case .pro: return "プロ"
        }
    }

    /// 購入成功時の案内文（種別別。純関数）。
    ///
    /// 文言は Apple の実挙動に合わせる: アップグレードは即時反映＋
    /// 旧プランの未経過分は日割り調整、ダウングレードは次回更新日に反映。
    ///
    /// `duringIntroUnlock` は購入時点で初月解放中だったかどうか。
    /// 解放中にスタンダードを新規購入した場合、有効プランは解放終了まで
    /// プロのままなので、その旨を補足する（プロ購入時は購入由来でプロが
    /// そのまま続くため補足しない）。
    public static func purchaseNotice(
        kind: PlanChangeKind,
        targetPlan: SubscriptionPlan,
        duringIntroUnlock: Bool = false
    ) -> String {
        let name = planDisplayName(targetPlan)
        switch kind {
        case .newPurchase:
            if duringIntroUnlock, targetPlan == .standard {
                return "\(name)を開始しました。初月解放期間が終わるまでプロが続き、終了後に\(name)へ切り替わります。"
            }
            return "\(name)を開始しました"
        case .upgrade:
            return "\(name)に変更しました。すぐに切り替わります。旧プランの未経過分は日割りで調整されます。"
        case .downgrade:
            return "次回更新日から\(name)に切り替わります。それまでは現在のプランのまま使えます"
        case .samePlan:
            return "すでに\(name)をご利用中です"
        }
    }

    /// 有効プランを判定する。
    ///
    /// 合成方式は **max方式**（2026-12-10 決定変更。技術設計書 §5.3）:
    /// 初月解放の期間中は、有効プラン = max（購入プラン, プロ解放）とし、
    /// 購入の有無にかかわらずプロが有効になる。解放が終わった後は
    /// 購入プラン（なければフリー）がそのまま効く。
    ///
    /// 由来（source）の付け方:
    /// - 解放期間中にプロを購入している場合は、購入が恒久的な付与なので
    ///   `.purchase` とする（解放終了後もそのままプロが続く）
    /// - 解放期間中にスタンダードを購入している場合は、有効プランの
    ///   付与元は解放なので `.introUnlock` とする。ただし購入情報
    ///   （`purchaseExpiresAt`）は保持し、解放終了と同時に購入プランが
    ///   `.purchase` として効き始める
    /// - 解放期間外は従来どおり、購入があれば `.purchase`、なければフリー
    public static func evaluate(
        purchased: PurchasedSubscription?,
        firstLaunchDate: Date?,
        now: Date
    ) -> EntitlementState {
        let introEnds = introEndsAt(firstLaunchDate: firstLaunchDate)
        let purchasedPlan = purchased.flatMap {
            SubscriptionProductID.plan(for: $0.productID)
        }

        if isIntroActive(firstLaunchDate: firstLaunchDate, now: now) {
            if purchasedPlan == .pro {
                return EntitlementState(
                    plan: .pro,
                    source: .purchase,
                    introEndsAt: introEnds,
                    purchaseExpiresAt: purchased?.expirationDate
                )
            }
            return EntitlementState(
                plan: .pro,
                source: .introUnlock,
                introEndsAt: introEnds,
                purchaseExpiresAt: purchased?.expirationDate
            )
        }
        if let purchased, let purchasedPlan {
            return EntitlementState(
                plan: purchasedPlan,
                source: .purchase,
                introEndsAt: introEnds,
                purchaseExpiresAt: purchased.expirationDate
            )
        }
        return .free
    }
}

// MARK: - 初回起動日の保持（再インストール抑止）

/// 日付を1つ保持するキー値ストアの抽象。端末ローカル（UserDefaults）と
/// iCloud Key-Value Store を同じ形で扱い、テストではフェイクに差し替える。
public protocol KeyValueDateStoring: AnyObject {
    func date(forKey key: String) -> Date?
    func setDate(_ date: Date?, forKey key: String)
}

/// UserDefaults のアダプタ。
public final class UserDefaultsDateStore: KeyValueDateStoring {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func date(forKey key: String) -> Date? {
        defaults.object(forKey: key) as? Date
    }

    public func setDate(_ date: Date?, forKey key: String) {
        if let date {
            defaults.set(date, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// iCloud Key-Value Store のアダプタ。
///
/// 値は timeIntervalSince1970 の Double で保持する（KVS の素の型に合わせる）。
/// iCloud の entitlement が無い環境（CI・未設定ビルド）では読み書きが
/// 静かに無効になるだけで、例外にはならない。抑止はベストエフォートで、
/// 完全な防止は不可能であることが §8 リスク1として明記されている。
public final class UbiquitousDateStore: KeyValueDateStoring {
    private let store: NSUbiquitousKeyValueStore

    public init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
    }

    public func date(forKey key: String) -> Date? {
        guard store.object(forKey: key) != nil else { return nil }
        let interval = store.double(forKey: key)
        guard interval > 0 else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    public func setDate(_ date: Date?, forKey key: String) {
        if let date {
            store.set(date.timeIntervalSince1970, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
        store.synchronize()
    }
}

/// 初回起動日（firstLaunchDate）の解決と記録（技術設計書 §5.2）。
///
/// 再インストールで端末ローカルが消えても iCloud 側の控えから復元し、
/// 初月解放のリセットを抑止する。解決規則:
/// - ローカルと iCloud の両方にあれば、**古い方**を正とする（後から
///   インストールし直した側の新しい日付で初月が伸びないように）
/// - 片方にしか無ければそれを正とし、もう片方へ控えを補う
/// - どちらにも無ければ初回起動として now を両方へ記録する
public final class FirstLaunchStore {
    public static let key = "entitlement.firstLaunchDate"

    private let local: KeyValueDateStoring
    private let cloud: KeyValueDateStoring?

    public init(local: KeyValueDateStoring, cloud: KeyValueDateStoring?) {
        self.local = local
        self.cloud = cloud
    }

    /// 標準構成（端末ローカル＋ iCloud KVS）。
    public static func makeDefault() -> FirstLaunchStore {
        FirstLaunchStore(
            local: UserDefaultsDateStore(),
            cloud: UbiquitousDateStore()
        )
    }

    /// 既に記録済みの初回起動日を、書き込まずに読む（読み取り専用）。
    ///
    /// 両方にあれば `resolveFirstLaunchDate` と同じく古い方を正とするが、
    /// 控えの補完や新規記録は一切行わない。アップグレードした既存ユーザー
    /// （このアプリの旧版を既に使っていた端末）かどうかを、状態を変えずに
    /// 判定するために使う（初回案内のゲート判定。中-3 対応）。
    public func existingFirstLaunchDate() -> Date? {
        let localDate = local.date(forKey: Self.key)
        let cloudDate = cloud?.date(forKey: Self.key)
        switch (localDate, cloudDate) {
        case let (l?, c?): return min(l, c)
        case let (l?, nil): return l
        case let (nil, c?): return c
        case (nil, nil): return nil
        }
    }

    /// 初回起動日を解決する。未記録なら now を記録して返す。
    @discardableResult
    public func resolveFirstLaunchDate(now: Date) -> Date {
        let localDate = local.date(forKey: Self.key)
        let cloudDate = cloud?.date(forKey: Self.key)

        let resolved: Date
        switch (localDate, cloudDate) {
        case let (l?, c?):
            resolved = min(l, c)
        case let (l?, nil):
            resolved = l
        case let (nil, c?):
            resolved = c
        case (nil, nil):
            resolved = now
        }

        // 控えの補完: 正と異なる（または無い）側へ書き戻す。
        if localDate != resolved {
            local.setDate(resolved, forKey: Self.key)
        }
        if let cloud, cloudDate != resolved {
            cloud.setDate(resolved, forKey: Self.key)
        }
        return resolved
    }
}

// MARK: - 機能ゲート

/// プランによる機能制限の単一モジュール（技術設計書 §5.3）。
///
/// 制限の適用箇所はここに集約し、画面側に散らさない。
/// フリー境界は要件書の決定に従う:
/// - 釣行で使える魚種は本命1種のみ（2種目以降は総数にのみ入り、
///   振り分けは iPhone 詳細で後から可能）
/// - 履歴は30日まで（降格時もデータは消さず、ロック表示。再加入で復活）
/// - 上限アラート・夜間モードはスタンダード以上
/// - 分析・サイズ記録・CSV 書き出しはプロのみ
public enum FeatureGate {

    /// フリーで履歴が見られる期間（日数）。
    public static let freeHistoryDays = 30

    /// キープ上限アラートが使えるか（スタンダード以上）。
    public static func canUseKeepLimit(plan: SubscriptionPlan) -> Bool {
        plan.rank >= SubscriptionPlan.standard.rank
    }

    /// 夜間モードが使えるか（スタンダード以上）。
    public static func canUseNightMode(plan: SubscriptionPlan) -> Bool {
        plan.rank >= SubscriptionPlan.standard.rank
    }

    /// 分析が使えるか（プロのみ。初月解放中は plan が .pro になるため自動的に可）。
    public static func canUseAnalysis(plan: SubscriptionPlan) -> Bool {
        plan == .pro
    }

    /// サイズ記録が使えるか（プロのみ）。
    public static func canRecordSize(plan: SubscriptionPlan) -> Bool {
        plan == .pro
    }

    /// CSV 書き出しが使えるか（プロのみ）。
    public static func canExportCSV(plan: SubscriptionPlan) -> Bool {
        plan == .pro
    }

    /// その釣行の履歴が見られるか。
    ///
    /// フリーは開始日時が「30日前以降」の釣行だけが見られる（ちょうど
    /// 30日前は見られる側に倒す）。スタンダード以上は無制限。
    /// ロックは表示だけの話で、データ自体は消さない（再加入で復活する）。
    public static func isHistoryVisible(
        plan: SubscriptionPlan,
        tripStartedAt: Date,
        now: Date
    ) -> Bool {
        guard plan == .free else { return true }
        let boundary = now.addingTimeInterval(-TimeInterval(freeHistoryDays * 24 * 3600))
        return tripStartedAt >= boundary
    }

    /// 釣行の「本命」魚種を導出する。
    ///
    /// 本命は釣行開始時に選んだ魚種であり、開始直後は Hit がまだ無いため
    /// 現在魚種（開始時に設定される）で代用する。Hit が入った後は、
    /// 最も早い有効 Hit の魚種が開始魚種と一致し続ける（開始時の +1 は
    /// 必ず本命で入るため）。論理削除済みの Hit は数えない。
    public static func favoriteSpeciesID(hits: [Hit], currentSpeciesID: UUID?) -> UUID? {
        let earliest = CatchStats.validHits(hits)
            .min { lhs, rhs in
                if lhs.caughtAt != rhs.caughtAt { return lhs.caughtAt < rhs.caughtAt }
                return lhs.createdAt < rhs.createdAt
            }
        return earliest?.speciesID ?? currentSpeciesID
    }

    /// その魚種が釣行で使えるか。
    ///
    /// フリーは本命1種のみ。スタンダード以上は全魚種が使える。
    /// 本命が未確定（nil）の場合は、選択そのものが本命の決定になるため
    /// 制限しない。
    public static func isSpeciesUsable(
        plan: SubscriptionPlan,
        speciesID: UUID,
        favoriteSpeciesID: UUID?
    ) -> Bool {
        guard plan == .free, let favoriteSpeciesID else { return true }
        return speciesID == favoriteSpeciesID
    }

    /// 使える魚種 ID の集合（リスト表示のロック判定用）。
    public static func usableSpeciesIDs(
        plan: SubscriptionPlan,
        candidateIDs: [UUID],
        favoriteSpeciesID: UUID?
    ) -> Set<UUID> {
        Set(candidateIDs.filter {
            isSpeciesUsable(plan: plan, speciesID: $0, favoriteSpeciesID: favoriteSpeciesID)
        })
    }
}

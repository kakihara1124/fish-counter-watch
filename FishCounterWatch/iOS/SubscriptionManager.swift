import Foundation
import StoreKit
#if canImport(UIKit)
import UIKit
#endif
import FishingCore

/// 課金のサービス層（iPhone 側。技術設計書 §5）。
///
/// 役割分担:
/// - StoreKit 2 とのやり取り（商品読み込み・購入・復元・状態監視）は本クラス
/// - プラン判定のロジックそのものは FishingCore の `EntitlementService`（純関数）
/// - 判定結果は Watch へ配信する（Watch は StoreKit を一切叩かない。§5.3）
///
/// 初月プロ解放は StoreKit のトライアルでは**なく**、アプリ内管理
/// （`FirstLaunchStore` の初回起動日＋30日）で実現する（決定A・§5.2）。
/// したがって .storekit / App Store Connect の商品に無料トライアルは
/// 設定しない。選ばなければ課金は発生せず、自動でフリーへ移行する。
@MainActor
@Observable
final class SubscriptionManager {

    /// 現在の有効プラン判定。画面はこれだけを見ればよい。
    private(set) var state: EntitlementState = .free
    /// 初回起動日（初月解放の起点）。
    private(set) var firstLaunchDate: Date
    /// 読み込み済みの商品（App Store Connect 登録前は StoreKit テスト
    /// 環境＝ .storekit 設定からのみ返る）。
    private(set) var products: [Product] = []
    /// 商品の読み込み中かどうか。
    private(set) var isLoadingProducts = false
    /// 購入・復元の結果メッセージ（画面表示用）。
    /// 復元は結果が成功・該当なし・失敗のどれでも必ずメッセージを出す
    /// （無表示だと「押しても反応がない」ように見えるため。項目24）。
    var notice: String?
    /// 復元の処理中かどうか（画面の処理中表示・二重タップ防止用）。
    private(set) var isRestoring = false
    /// 管理画面を開いている途中かどうか（同上）。
    private(set) var isOpeningManageSubscriptions = false

    private let appModel: AppModel
    /// 直近に解決した購入（時間経過による再判定に使う）。
    private var lastPurchased: PurchasedSubscription?
    private var updatesTask: Task<Void, Never>?
    private var started = false

    init(appModel: AppModel) {
        self.appModel = appModel
        let firstLaunch = FirstLaunchStore.makeDefault().resolveFirstLaunchDate(now: Date())
        self.firstLaunchDate = firstLaunch
        self.state = EntitlementService.evaluate(
            purchased: nil, firstLaunchDate: firstLaunch, now: Date())
    }

    // MARK: - 起動

    /// 起動時に1回だけ呼ぶ。商品読み込み・現在の購入状態の反映・
    /// Transaction 更新の監視を始める。
    func start() {
        guard !started else { return }
        started = true
        publishState()
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = update {
                    await transaction.finish()
                }
                await self.refreshEntitlements()
            }
        }
        Task { [weak self] in
            await self?.loadProducts()
            await self?.refreshEntitlements()
        }
    }

    // MARK: - 商品

    func loadProducts() async {
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(for: SubscriptionProductID.all)
            // 表示順はプランの序列（スタンダード→プロ）に揃える。
            products = loaded.sorted {
                (SubscriptionProductID.plan(for: $0.id)?.rank ?? 0)
                    < (SubscriptionProductID.plan(for: $1.id)?.rank ?? 0)
            }
        } catch {
            // 商品が引けない環境（ASC 未登録など）では空のままにし、
            // 画面側は静的な価格表示にフォールバックする。
            products = []
        }
    }

    func product(for plan: SubscriptionPlan) -> Product? {
        products.first { SubscriptionProductID.plan(for: $0.id) == plan }
    }

    /// 購入済みのプランそのもの（有効プランとは別）。
    ///
    /// max方式では初月解放中にスタンダードを購入すると有効プランは
    /// プロ（由来 introUnlock）になるため、`state` からは購入済み
    /// プランが分からない。プラン画面の行表示（購入済み／変更する）は
    /// こちらを正とする。
    var purchasedPlan: SubscriptionPlan? {
        lastPurchased.flatMap { SubscriptionProductID.plan(for: $0.productID) }
    }

    // MARK: - 購入・復元・管理

    /// 購入する。成功したら購入状態を読み直して即時反映する（§5.4）。
    ///
    /// 成功時は種別（新規購入／アップグレード／ダウングレード）に応じた
    /// notice を必ず出す。特にダウングレードは次回更新時まで有効プランが
    /// 変わらず画面が無変化になるため、案内がないと切り替わったか
    /// 分からない（プラン切り替えUX修正）。
    ///
    /// ただし成功 notice は取引が `.verified` のときだけ出す。`.unverified`
    /// では entitlement が更新されないため、成功と誤認させない文言にする
    /// （レビュー中1対応）。
    func purchase(_ product: Product) async {
        notice = nil
        // 種別判定は購入「前」の購入済みプランで行う。購入後の読み直しでは
        // ダウングレード時に旧プランのまま返るため、対象プランは商品から取る。
        let previousPurchasedPlan = purchasedPlan
        let targetPlan = SubscriptionProductID.plan(for: product.id)
        // 初月解放中かどうかは購入「前」の状態で取る（購入後の読み直しでは
        // 由来が変わりうるため）。解放中スタンダード購入時の補足文に使う。
        let wasIntroUnlock = state.source == .introUnlock
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    await refreshEntitlements()
                    if let targetPlan {
                        notice = EntitlementService.purchaseNotice(
                            kind: EntitlementService.planChangeKind(
                                from: previousPurchasedPlan, to: targetPlan),
                            targetPlan: targetPlan,
                            duringIntroUnlock: wasIntroUnlock)
                    }
                case .unverified:
                    // 検証できていない取引は entitlement に数えられない
                    // （refreshEntitlements は verified のみ対象）ため、
                    // 成功文は出さず、確認できなかった旨だけを伝える。
                    await refreshEntitlements()
                    notice = "購入の確認ができませんでした。反映されていない場合は、しばらくしてから「購入を復元」でもう一度お試しください。"
                }
            case .userCancelled:
                break
            case .pending:
                notice = "購入は承認待ちです。承認されると自動で反映されます。"
            @unknown default:
                break
            }
        } catch {
            notice = "購入を完了できませんでした。通信環境を確認してもう一度お試しください。"
        }
    }

    // 購入成功時の案内文は FishingCore の `EntitlementService.purchaseNotice`
    // （純関数・テスト対象）に一元化している。

    /// 購入の復元（審査必須の導線。§5.4）。`AppStore.sync()` 後に読み直す。
    ///
    /// 結果は成功・該当なし・失敗の全てで `notice` に出す（項目24:
    /// 成功時に無表示だと、初月解放中でプラン表示が変わらない場合に
    /// 画面が完全に無変化になり「押しても反応がない」ように見えた）。
    func restore() async {
        notice = nil
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
        } catch {
            notice = "復元を確認できませんでした。通信環境を確認してもう一度お試しください。"
            return
        }
        await refreshEntitlements()
        // 購入の有無は lastPurchased で判定する。max方式（2026-12-10）では
        // 初月解放中にスタンダードを復元すると state.source が
        // .introUnlock になるため、source で判定すると「見つからない」と
        // 誤報してしまう。
        if lastPurchased == nil {
            notice = "復元できる購入が見つかりませんでした。"
        } else {
            notice = "購入を復元しました。"
        }
    }

    /// App Store のサブスクリプション管理画面を開く（解約の導線。
    /// プラン変更はプラン画面の各プランのボタンから直接行う）。
    ///
    /// 開けない環境（商品未登録・購入履歴なし・シーン取得失敗など）では
    /// エラーを握り潰さず、開けなかった旨と App Store アプリ側の代替
    /// 導線を `notice` に出す（項目24: 従来は `try?` で無反応だった）。
    func showManageSubscriptions() async {
        #if canImport(UIKit)
        notice = nil
        isOpeningManageSubscriptions = true
        defer { isOpeningManageSubscriptions = false }
        let fallbackNotice = "サブスクリプションの管理画面を開けませんでした。App Store アプリの「サブスクリプション」からも確認・解約できます。"
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else {
            notice = fallbackNotice
            return
        }
        do {
            try await AppStore.showManageSubscriptions(in: scene)
        } catch {
            notice = fallbackNotice
        }
        await refreshEntitlements()
        #endif
    }

    // MARK: - 判定の更新

    /// StoreKit の現在のエンタイトルメントを読み直し、判定を更新する。
    func refreshEntitlements() async {
        var purchased: [PurchasedSubscription] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            // 取り消し（返金）済みは無効。対象商品以外も数えない。
            guard transaction.revocationDate == nil else { continue }
            guard SubscriptionProductID.plan(for: transaction.productID) != nil else { continue }
            purchased.append(PurchasedSubscription(
                productID: transaction.productID,
                expirationDate: transaction.expirationDate
            ))
        }
        lastPurchased = EntitlementService.resolvePurchased(purchased, now: Date())
        reevaluate()
    }

    /// 時間経過だけによる再判定（初月解放の終了・購入の失効）。
    /// 画面の再表示や定期読み直しのたびに呼んでよい（安価で冪等）。
    func reevaluate() {
        let newState = EntitlementService.evaluate(
            purchased: lastPurchased,
            firstLaunchDate: firstLaunchDate,
            now: Date()
        )
        if newState != state {
            state = newState
        }
        publishState()
    }

    /// 判定結果を Watch へ配信する。applicationContext は最新状態で
    /// 上書きされる経路なので、呼びすぎても害はない。
    private func publishState() {
        if let data = state.encodedData() {
            appModel.publishEntitlement(data)
        }
    }

    // MARK: - 表示用

    /// 初月解放の残り日数（解放中でなければ nil）。
    var introDaysRemaining: Int? {
        guard state.source == .introUnlock, let ends = state.introEndsAt else { return nil }
        let seconds = ends.timeIntervalSince(Date())
        guard seconds > 0 else { return 0 }
        return Int(ceil(seconds / (24 * 3600)))
    }
}

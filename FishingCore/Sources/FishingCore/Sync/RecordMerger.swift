import Foundation
import SwiftData

/// マージ結果。
public enum MergeOutcome: String, Sendable, Equatable {
    /// 新規レコードとして挿入した。
    case inserted
    /// 既存レコードへ新しいスナップショットを適用した。
    case updated
    /// 受信したスナップショットの方が古く、適用しなかった（最終更新優先）。
    case ignoredStale
    /// 同じ updatedAt の再送であり、適用しなかった（冪等な重複受信）。
    case ignoredDuplicate
    /// 全データ削除の世代により復活を抑止した（重大-2 対応）。
    case suppressedByDeletionEpoch
}

/// 受信したスナップショットをローカルストアへ適用するマージ処理（技術設計書 §3.5）。
///
/// ルールは全レコード共通で、ケース別の扱いはこの単純な規則から導かれる:
/// - **最終更新優先**: `updatedAt` が既存より新しいスナップショットだけを適用する
/// - **削除 vs 編集**: 論理削除も `isLogicallyDeleted` を含む通常のスナップショットとして扱う。
///   削除の方が新しければ削除が勝ち、編集の方が新しければ編集が勝つ（＝復活する）。
///   特別扱いしないことで、順序不同の配送でも両デバイスの結果が一致する
/// - **Trip 終了 vs Hit 追加**: Hit は独立レコードの追記なので、終了済み Trip への
///   Hit 追加（iPhone の事後修正 = origin.manual）もそのまま適用する。
///   Trip 側の state は Trip 自身の updatedAt で決まり、Hit の到着で
///   終了済み Trip が active に戻ることはない（Trip のスナップショットが別途必要）
/// - **Species 改名・削除 vs 進行中釣行**: Species は独立レコードとしてそのまま適用する。
///   進行中 Trip への影響（表示名の解決）は読み取り側の責務
/// - **全データ削除の世代（重大-2 対応で例外を追加）**: 全削除は通常の編集
///   競合ではなくユーザーの明示的な消去操作であるため、LWW の例外として
///   削除世代で復活を抑止する。さらに、世代以前に開始された釣行の
///   削除スナップショット自体も LWW の例外として強制適用する
///   （再レビュー 中-再1: 削除後に Watch 側で更新された Trip に対して
///   削除スナップショットが stale になる残経路の対策）。規則の詳細は
///   `DeletionEpoch.swift`（`DeletionGuard`）を参照。世代は本処理が
///   `SyncStateStore` へ永続化し、以後の受信判定に使う
///
/// 注意: 世代の記録を除き、本処理はコンテキストへ変更を加えるだけで
/// save はしない。保存と ack 返信は呼び出し側（`SyncCoordinator`）の責務。
/// （世代の保存は `SyncStateStore` が自身で save する。）
public enum RecordMerger {

    @discardableResult
    public static func apply(_ payload: SyncPayload, in context: ModelContext) throws -> MergeOutcome {
        switch payload {
        case .trip(let dto): return try applyTrip(dto, in: context)
        case .hit(let dto): return try applyHit(dto, in: context)
        case .species(let dto): return try applySpecies(dto, in: context)
        case .place(let dto): return try applyPlace(dto, in: context)
        case .field(let dto): return try applyField(dto, in: context)
        case .deletionEpoch(let dto): return try applyDeletionEpoch(dto, in: context)
        }
    }

    /// 削除世代の受信: 世代を台帳へ記録する（最大値のみ保持）。
    /// 世代自体は業務レコードではないため、適用結果は常に .updated 扱いとし、
    /// 呼び出し側の「リモート変更が適用された」通知を発火させる。
    ///
    /// 受信側の突き合わせ（中-3 対応）: 世代を保存した後、ローカルに残って
    /// いる「`startedAt <= epoch` かつ論理削除されていない Trip」を走査し、
    /// 論理削除を適用する。削除スナップショットが世代より先に届いた場合は
    /// そのスナップショットは LWW で stale として破棄されており、世代の
    /// 到着後に再適用の契機がないため、ここで世代以前開始の Trip を直接
    /// 落とさないと Watch ローカルに active なまま残ってしまう。
    /// 世代より後に開始された釣行（削除後に正規に始めたもの）は対象に
    /// しない。Hit は親 Trip が削除済みになれば既存の抑止（親削除済み
    /// チェック）と読み取り除外が効くため、ここでは Trip 側だけを処理する。
    private static func applyDeletionEpoch(
        _ dto: DeletionEpochDTO, in context: ModelContext
    ) throws -> MergeOutcome {
        let store = SyncStateStore(context: context)
        try store.saveDeletionEpoch(dto.deletedAt)
        // 保存後の実効世代（既に新しい世代があればそちら）で突き合わせる。
        let epoch = (try? store.loadDeletionEpoch()) ?? dto.deletedAt
        let allTrips = try context.fetch(FetchDescriptor<Trip>())
        for trip in allTrips where !trip.isLogicallyDeleted && trip.startedAt <= epoch {
            trip.isLogicallyDeleted = true
            if trip.updatedAt < epoch { trip.updatedAt = epoch }
        }
        return .updated
    }

    /// 現在の削除世代を台帳から読む（未記録なら nil）。
    private static func currentEpoch(in context: ModelContext) -> Date? {
        try? SyncStateStore(context: context).loadDeletionEpoch()
    }

    // MARK: - 型ごとの適用

    private static func applyTrip(_ dto: TripDTO, in context: ModelContext) throws -> MergeOutcome {
        // 削除世代: 世代より前に始まった釣行の非削除スナップショットは、
        // 削除後の継続操作による更新でも復活させない（重大-2）。
        if DeletionGuard.suppressesTrip(
            startedAt: dto.startedAt,
            isLogicallyDeleted: dto.isLogicallyDeleted,
            epoch: currentEpoch(in: context)
        ) {
            return .suppressedByDeletionEpoch
        }
        guard let existing = try fetchTrip(id: dto.id, in: context) else {
            context.insert(dto.makeModel())
            return .inserted
        }
        // 削除世代（中-再1 対応）: 世代以前に開始された釣行の削除
        // スナップショットは LWW を経ずに強制適用する。削除後に Watch 側で
        // 釣行が更新されている（魚種切替で updatedAt が進む等）と、削除
        // スナップショット（updatedAt＝削除時刻）が stale 扱いになり、
        // 削除済み釣行が Watch で active のまま残ってしまうため。
        // 世代がない場合・世代より後に開始された釣行は従来どおり LWW
        // （正規の削除競合の意味論を壊さない）。
        if dto.isLogicallyDeleted,
           let epoch = currentEpoch(in: context),
           dto.startedAt <= epoch {
            dto.apply(to: existing)
            return .updated
        }
        switch decision(incoming: dto.updatedAt, existing: existing.updatedAt) {
        case .update:
            applyTripPreservingPlace(dto, to: existing)
            return .updated
        case .duplicate:
            return .ignoredDuplicate
        case .stale:
            return .ignoredStale
        }
    }

    /// Trip スナップショットの適用。ただし `placeID` だけはフィールド単位の
    /// 最終更新優先にする（実機フィードバック項目30）。
    ///
    /// 場所の割り当ては iPhone 詳細だけの操作で、Watch は場所を知らないまま
    /// 釣行スナップショット（魚種切替・終了など、placeID=nil・placeAssignedAt
    /// は受信済みの古い値）を送る。レコード全体の LWW でそのまま適用すると、
    /// iPhone で付けた場所が Watch 側の無関係な更新で消えてしまう。
    /// そのため、受信側の `placeAssignedAt` の方が新しい場合は placeID と
    /// placeAssignedAt を受信側の値に保つ。明示的な解除（未設定に戻す）も
    /// assignPlace が placeAssignedAt を進めて送るため、正しく伝播する。
    ///
    /// 旧ビルド同士の移行期（双方 placeAssignedAt=nil）への保護: 受信側に
    /// 場所があり、届いたスナップショットに場所が無い場合は、割り当て
    /// 解除と区別がつかないため受信側を保つ（Watch は場所を表示しない
    /// ため実害は小さく、次に時刻つきの割り当て／解除が届けば収束する）。
    ///
    /// 適用範囲の明記（レビュー中-2）: このフィールド単位LWWは、レコード
    /// 全体の decision が `.update` のときにだけ発動する補助ガードであり、
    /// stale / duplicate と判定されたスナップショットは場所ごと丸ごと
    /// 破棄される。現行の `assignPlace` は placeAssignedAt と updatedAt を
    /// 同時刻で進めるため通常経路では問題にならない。また削除世代の
    /// 強制適用経路（論理削除スナップショット）は場所保持を経由しない
    /// （削除済み釣行に場所の意味はないため意図的）。
    private static func applyTripPreservingPlace(_ dto: TripDTO, to existing: Trip) {
        let existingPlaceID = existing.placeID
        let existingPlaceAssignedAt = existing.placeAssignedAt
        dto.apply(to: existing)
        let incomingStamp = dto.placeAssignedAt
        let existingStamp = existingPlaceAssignedAt
        let preserve: Bool
        if incomingStamp == nil && existingStamp == nil {
            preserve = dto.placeID == nil && existingPlaceID != nil
        } else {
            preserve = (incomingStamp ?? .distantPast) < (existingStamp ?? .distantPast)
        }
        if preserve {
            existing.placeID = existingPlaceID
            existing.placeAssignedAt = existingPlaceAssignedAt
        }
    }

    private static func applyHit(_ dto: HitDTO, in context: ModelContext) throws -> MergeOutcome {
        if !dto.isLogicallyDeleted {
            // 削除世代: 世代以前に作られたヒットは復活させない（重大-2）。
            if DeletionGuard.suppressesHit(
                createdAt: dto.createdAt,
                isLogicallyDeleted: dto.isLogicallyDeleted,
                epoch: currentEpoch(in: context)
            ) {
                return .suppressedByDeletionEpoch
            }
            // 親 Trip が受信側で論理削除済みなら、その釣行への後付け
            // ヒット（削除後の継続操作で作られたものを含む）は受けない。
            // リポジトリ層の `addHit` が tripDeleted を投げる規則と揃える。
            // 親が未着の場合は孤児として一旦受けるが、読み取り側
            // （allValidHits 等）が削除済み Trip の Hit を除外するため
            // 表示・集計・書き出しには出ない。
            if let parent = try fetchTrip(id: dto.tripID, in: context),
               parent.isLogicallyDeleted {
                return .suppressedByDeletionEpoch
            }
        }
        guard let existing = try fetchHit(id: dto.id, in: context) else {
            context.insert(dto.makeModel())
            return .inserted
        }
        switch decision(incoming: dto.updatedAt, existing: existing.updatedAt) {
        case .update:
            dto.apply(to: existing)
            return .updated
        case .duplicate:
            return .ignoredDuplicate
        case .stale:
            return .ignoredStale
        }
    }

    private static func applySpecies(_ dto: SpeciesDTO, in context: ModelContext) throws -> MergeOutcome {
        guard let existing = try fetchSpecies(id: dto.id, in: context) else {
            context.insert(dto.makeModel())
            return .inserted
        }
        switch decision(incoming: dto.updatedAt, existing: existing.updatedAt) {
        case .update:
            dto.apply(to: existing)
            return .updated
        case .duplicate:
            return .ignoredDuplicate
        case .stale:
            return .ignoredStale
        }
    }

    /// Field の適用。Species と同じ LWW（削除世代の抑止は付けない。
    /// マスタは `DeletionEpoch.swift` の設計どおり世代抑止の対象外）。
    private static func applyField(_ dto: FieldDTO, in context: ModelContext) throws -> MergeOutcome {
        guard let existing = try fetchField(id: dto.id, in: context) else {
            context.insert(dto.makeModel())
            return .inserted
        }
        switch decision(incoming: dto.updatedAt, existing: existing.updatedAt) {
        case .update:
            dto.apply(to: existing)
            return .updated
        case .duplicate:
            return .ignoredDuplicate
        case .stale:
            return .ignoredStale
        }
    }

    private static func applyPlace(_ dto: PlaceDTO, in context: ModelContext) throws -> MergeOutcome {
        guard let existing = try fetchPlace(id: dto.id, in: context) else {
            context.insert(dto.makeModel())
            return .inserted
        }
        switch decision(incoming: dto.updatedAt, existing: existing.updatedAt) {
        case .update:
            dto.apply(to: existing)
            return .updated
        case .duplicate:
            return .ignoredDuplicate
        case .stale:
            return .ignoredStale
        }
    }

    // MARK: - 内部

    private enum Decision {
        case update
        case duplicate
        case stale
    }

    /// 最終更新優先の判定。同値（再送）は duplicate として冪等に無視する。
    ///
    /// 既知の限界: 両デバイスで同一 updatedAt のまま内容だけが異なる編集が起きた場合
    /// （時計の解像度・同時編集）、後着を無視するため内容が食い違う可能性がある。
    /// 実運用では updatedAt に端末時刻を使う前提で、同時刻衝突は発生頻度が極めて低く、
    /// 次の編集で再び収束するため v1 では許容する。
    private static func decision(incoming: Date, existing: Date) -> Decision {
        if incoming > existing { return .update }
        if incoming == existing { return .duplicate }
        return .stale
    }

    private static func fetchTrip(id: UUID, in context: ModelContext) throws -> Trip? {
        let descriptor = FetchDescriptor<Trip>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    private static func fetchHit(id: UUID, in context: ModelContext) throws -> Hit? {
        let descriptor = FetchDescriptor<Hit>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    private static func fetchSpecies(id: UUID, in context: ModelContext) throws -> Species? {
        let descriptor = FetchDescriptor<Species>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    private static func fetchPlace(id: UUID, in context: ModelContext) throws -> Place? {
        let descriptor = FetchDescriptor<Place>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }

    private static func fetchField(id: UUID, in context: ModelContext) throws -> Field? {
        let descriptor = FetchDescriptor<Field>(predicate: #Predicate { $0.id == id })
        return try context.fetch(descriptor).first
    }
}

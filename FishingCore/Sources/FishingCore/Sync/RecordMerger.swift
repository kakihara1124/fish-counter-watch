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
///
/// 注意: 本処理はコンテキストへ変更を加えるだけで save はしない。
/// 保存と ack 返信は呼び出し側（`SyncCoordinator`）の責務。
public enum RecordMerger {

    @discardableResult
    public static func apply(_ payload: SyncPayload, in context: ModelContext) throws -> MergeOutcome {
        switch payload {
        case .trip(let dto): return try applyTrip(dto, in: context)
        case .hit(let dto): return try applyHit(dto, in: context)
        case .species(let dto): return try applySpecies(dto, in: context)
        case .place(let dto): return try applyPlace(dto, in: context)
        }
    }

    // MARK: - 型ごとの適用

    private static func applyTrip(_ dto: TripDTO, in context: ModelContext) throws -> MergeOutcome {
        guard let existing = try fetchTrip(id: dto.id, in: context) else {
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

    private static func applyHit(_ dto: HitDTO, in context: ModelContext) throws -> MergeOutcome {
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
}

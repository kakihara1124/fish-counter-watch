import Foundation
import SwiftData
@testable import FishingCore

/// テスト用のインメモリ ModelContext を作る（リポジトリ／同期テスト用）。
func makeInMemoryContext() throws -> ModelContext {
    let container = try ModelContainer.fishingCore(isStoredInMemoryOnly: true)
    return ModelContext(container)
}

/// テスト用の Hit ファクトリ。
func makeHit(
    tripID: UUID,
    speciesID: UUID,
    at seconds: TimeInterval,
    kept: Bool = true,
    deleted: Bool = false,
    sizeCm: Double? = nil
) -> Hit {
    let hit = Hit(
        tripID: tripID,
        speciesID: speciesID,
        caughtAt: Date(timeIntervalSince1970: seconds),
        isKept: kept,
        sizeCm: sizeCm
    )
    hit.isDeleted = deleted
    return hit
}

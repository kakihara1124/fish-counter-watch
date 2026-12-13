import Foundation
import SwiftData

/// スキーマ v1（技術設計書 §2.7）。
///
/// `VersionedSchema` + `SchemaMigrationPlan` を初版から導入する（後付けは移行テストが困難なため）。
/// 以降のスキーマ変更は、新バージョン（SchemaV2...）を追加する形でのみ行う。
public enum FishingSchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    public static var models: [any PersistentModel.Type] {
        // SyncPendingEvent / SyncAppliedMark / SyncDeletionEpochRecord は
        // 同期の台帳（端末ローカル専用。WatchConnectivity の同期対象ではない）。
        // レビュー 2-1 対応で追加。SyncDeletionEpochRecord は重大-2 対応
        // （削除世代の永続化）で追加。モデルの追加は lightweight migration。
        // Field（フィールドマスタ）は実機フィードバック項目12（2026-12-12）
        // で追加。同期台帳モデル追加の前例に倣い V1 へ追加し lightweight
        // migration とする。Trip.fieldID の追加（Optional・デフォルト nil）
        // も同じく lightweight で収まる。
        // Hit.latitude / longitude（タップごとのGPS記録。2026-12-14）も
        // Optional・デフォルト nil の追加のため、同じく V1 への追加のみで
        // lightweight migration に収まる。
        [Trip.self, Hit.self, Species.self, Place.self, Field.self, SyncPendingEvent.self, SyncAppliedMark.self, SyncDeletionEpochRecord.self]
    }
}

/// 移行計画。v1 のみのため移行ステージはまだ無い。
/// フィールド追加・任意化などの変更は lightweight migration で収まるよう設計する（§2.7）。
public enum FishingMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [FishingSchemaV1.self]
    }

    public static var stages: [MigrationStage] {
        []
    }
}

public extension ModelContainer {
    /// FishingCore の標準 ModelContainer を作る。
    /// アプリ側（iPhone / Watch）はこのファクトリ経由でコンテナを生成し、
    /// モデル定義の食い違いを防ぐ。
    static func fishingCore(isStoredInMemoryOnly: Bool = false) throws -> ModelContainer {
        let schema = Schema(versionedSchema: FishingSchemaV1.self)
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: isStoredInMemoryOnly
        )
        return try ModelContainer(
            for: schema,
            migrationPlan: FishingMigrationPlan.self,
            configurations: configuration
        )
    }
}

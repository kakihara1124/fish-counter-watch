# FishingCore

釣りカウンターアプリ（Fish Counter Watch）の共有 Swift Package。
iPhone アプリと Apple Watch アプリの両ターゲットから参照し、**データ層とドメインロジックのみ**を共有する（画面コードは各プラットフォーム別。技術設計書 §1.1）。

- 対応: iOS 26 / watchOS 26（テスト実行用に macOS 26 も宣言）
- 依存: SwiftData / Foundation のみ（外部ライブラリなし）

## 構成

```
Sources/FishingCore/
├── Models/
│   ├── Enums.swift        … TripState / TripKind / HitOrigin
│   ├── Trip.swift         … 釣行（開始〜終了の単位）。GPS・場所ID・上限・潮汐スナップショットを保持
│   ├── Hit.swift          … 1匹の記録（追記型）。speciesID 参照、isKept、sizeCm（内部は常に cm）
│   ├── Species.swift      … 魚種マスタ。改名は name の変更だけで全履歴に反映
│   ├── Place.swift        … 場所マスタ（名前は後付け。M7b）
│   └── TideSnapshot.swift … 当日の満干潮スナップショット（Codable 値型。Trip に埋め込む）
├── Schema/
│   └── FishingSchema.swift … VersionedSchema (SchemaV1) + MigrationPlan + ModelContainer ファクトリ
├── Domain/                … 純粋関数のみ（永続化・UI に依存しない）
│   ├── CatchStats.swift   … 総数／魚種別／キープ数の集計
│   ├── KeepLimit.swift    … 上限判定（未満／接近80%／到達）。母数はキープ数
│   ├── Undo.swift         … Undo 対象（最後の有効 Hit）の選定のみ
│   ├── SizeConversion.swift … cm⇔inch 変換（丸めはプロトタイプ準拠）
│   ├── Milestone.swift    … 魚種ごと10匹の節目判定
│   └── SpeciesOrdering.swift … 頻度順（既定）／50音順／手動順
├── Repositories/
│   └── TripRepository.swift … SwiftData の読み書き。即時 save、進行中 Trip の復元、
│                              魚種マスタ CRUD、プリセット投入、場所の後付け
├── Sync/                  … WatchConnectivity 同期（§3）
│   ├── RecordDTOs.swift   … レコード単位スナップショット（Codable）とモデル⇄DTO 変換
│   ├── SyncEvent.swift    … SyncEvent / SyncPayload / SyncAck（累積 ack）
│   ├── RecordMerger.swift … 最終更新優先マージ（§3.5 のケース別ルール）
│   ├── SyncOutbox.swift   … 未 ack イベントの保持（レコード単位で合体）
│   ├── SyncTransport.swift … 伝送抽象 + WCSession 最小実装
│   └── SyncCoordinator.swift … リポジトリ⇄伝送⇄マージ⇄ack の配線
└── Presets/
    └── SpeciesPresets.swift … 地域プリセット（日本18種）
Tests/FishingCoreTests/    … ドメインロジック／リポジトリ／同期マージの XCTest
```

## 設計上の約束（技術設計書より）

- **全エンティティ共通**: `id: UUID`、`createdAt` / `updatedAt`、論理削除 `isDeleted`。物理削除は v1 では行わない
- **CloudKit 互換**: 全プロパティはデフォルト値または Optional。unique 制約は使わず、ID の一意性はリポジトリ層（アプリ層）で担保する
- **参照は ID で持つ**: Hit → Trip / Species、Trip → Place はリレーションではなく UUID 参照（WatchConnectivity のレコード単位 upsert と同期の最終更新優先に合わせた形）
- **時刻**: すべて絶対時刻（Date）で保存し、Trip / Hit に `timeZoneID` を保持。日付・時間帯集計は釣行の TZ 基準で解釈する
- **Undo**: 「最後の有効 Hit への論理削除」として表現する。対象選定は `Undo.target(in:)`、実際の削除（isDeleted 更新・save・同期イベント発行）はリポジトリ層の責務
- **分析原則**: 予測・断定・おすすめのための派生値（スコア等）はデータ構造に保存しない。保存するのは事実（時刻・魚種・条件）のみ

## 次に作るもの（このパッケージの外／後続フェーズ）

1. **リポジトリ層**: SwiftData の読み書き（+1 の即時永続化、進行中 Trip の復元、Undo の論理削除の実行、プリセット投入時の重複チェック、ID upsert）を担う層。アプリ側ターゲットに置くか、本パッケージに `Repositories` を追加するかは実装時に決める
2. **WatchConnectivity 同期**: Trip / Hit の差分イベント送信（transferUserInfo、レコード単位 upsert）、ack 方式の未同期管理、iPhone → Watch への設定・マスタ・プラン状態の配信
3. **EntitlementService**（iPhone 側）: StoreKit 2 のエンタイトルメントと「初月は課金登録なしで Pro 解放」（firstLaunchDate 管理）を統合し、有効プランを一元判定する。Watch へは判定結果のみ配信する
4. **潮汐パーサ**: 気象庁データの取得・パースと TideCache（本パッケージには当日スナップショット型のみ。キャッシュ実体は iPhone 側で管理）
5. **AppSettings / EntitlementState モデル**: 設定とプラン状態の単一レコード。スキーマ追加時は SchemaV2 として版を上げること

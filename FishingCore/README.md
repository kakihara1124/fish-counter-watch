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
- **Undo**: 「最後の有効 Hit への論理削除」として表現する。対象選定は `Undo.target(in:)`、実際の削除（isDeleted 更新・save・同期イベント発行）はリポジトリ層（`TripRepository.undoLastHit(tripID:)`）の責務
- **即時永続化と復元**: リポジトリの変更操作はすべて操作のたびに `save()` する。起動時は `TripRepository.activeTrip()` で進行中 Trip を取得し、カウンター画面へ直接戻る（§1.4）。現在魚種は §2.2 に専用フィールドを持たないため、最後の有効 Hit の魚種から導出する（`currentSpeciesID(forTrip:)`）。初ヒット前の魚種選択はアプリ実行中の UI 状態として保持する
- **魚種マスタの削除**: 論理削除で候補から外れるが、レコードが残るため過去 Hit の表示名は常に解決できる（`speciesName(id:)`）。改名は ID 参照により全履歴へ自動反映される。プリセット再投入では、論理削除済みを含めて存在判定し、ユーザーが消した魚種を復活させない
- **分析原則**: 予測・断定・おすすめのための派生値（スコア等）はデータ構造に保存しない。保存するのは事実（時刻・魚種・条件）のみ

## 同期の設計（§3 の実装メモ）

- **経路**: 釣行データの主経路は WatchConnectivity。Watch は CloudKit に直接参加せず、iPhone 経由で iCloud に上がる（§3.1）
- **イベント**: レコード全体のスナップショット（DTO）を `transferUserInfo` で送る upsert 方式。差分イベントにしないことで到着順序への依存をなくす。リポジトリの変更は `onRecordChange` で `SyncCoordinator` に渡り、イベント化・送信・ack 管理は Coordinator が担う
- **マージ**: `RecordMerger` が `updatedAt` の最終更新優先で適用する。論理削除も通常のスナップショットとして扱うため、「削除 vs 編集」は特別扱いなしに newer-wins で収束する（§3.5）。終了済み Trip への Hit 追加（事後修正）も独立レコードとしてそのまま適用され、Trip が active に戻ることはない
- **ack**: 受信側は適用済みレコードの印（recordID → updatedAt）を累積 ack として `updateApplicationContext` で返す。送信側は `SyncOutbox` で未 ack を保持し、未同期の可視化と再送に使う。イベントはレコード単位で合体（最新スナップショットのみ保持）される
- **エコー防止**: 受信マージはリポジトリを経由せずコンテキストへ直接適用するため、受信が新たな送信イベントを生むことはない

## 次に作るもの（後続フェーズ）

1. **Watch UI / iPhone UI**: 画面コードは各プラットフォームのアプリターゲット側（本パッケージには入れない）。WCS の delegate コールバックが別キューで来るため、UI フェーズでは `SyncCoordinator` の呼び出しをリポジトリのコンテキスト（メイン）へ寄せるディスパッチをアプリ側で用意する
2. **EntitlementService**（iPhone 側）: StoreKit 2 のエンタイトルメントと「初月は課金登録なしで Pro 解放」（firstLaunchDate 管理）を統合し、有効プランを一元判定する。Watch へは判定結果のみ配信する。配信は本同期層の経路に乗せる想定だが、設定・プラン状態のモデル（AppSettings / EntitlementState）は未追加のため、追加時は SchemaV2 として版を上げること
3. **iPhone → Watch の設定配信**: 魚種マスタは本同期層で双方向に流れる。AppSettings（上限既定値・夜間モード・単位）と潮汐サマリ（当日分）の配信は、上記モデル追加とあわせて `updateApplicationContext` 経路を実装する
4. **潮汐パーサ**: 気象庁データの取得・パースと TideCache（本パッケージには当日スナップショット型のみ。キャッシュ実体は iPhone 側で管理）

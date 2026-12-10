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
│   ├── TripAnalytics.swift … 分析タブ向け基本集計（KPI／魚種別構成比／月別／時間帯別。フェーズA-2）
│   ├── KeepLimit.swift    … 上限判定（未満／接近80%／到達）。母数はキープ数
│   ├── Undo.swift         … Undo 対象（最後の有効 Hit）の選定のみ
│   ├── SizeConversion.swift … cm⇔inch 変換（丸めはプロトタイプ準拠）
│   ├── Milestone.swift    … 魚種ごと10匹の節目判定
│   └── SpeciesOrdering.swift … 頻度順（既定）／50音順／手動順
├── Repositories/
│   ├── TripRepository.swift … SwiftData の読み書き。即時 save、進行中 Trip の復元、
│   │                          魚種マスタ CRUD、プリセット投入、場所の後付け、事後修正 API
│   └── RepositoryError.swift … リポジトリの状態検証エラー（Trip 不在・削除済み・終了済み）
├── Sync/                  … WatchConnectivity 同期（§3）
│   ├── RecordDTOs.swift   … レコード単位スナップショット（Codable）とモデル⇄DTO 変換
│   ├── SyncEvent.swift    … SyncEvent / SyncPayload / SyncAck（累積 ack）
│   ├── RecordMerger.swift … 最終更新優先マージ（§3.5 のケース別ルール）
│   ├── SyncOutbox.swift   … 未 ack イベントの保持（レコード単位で合体、永続化つき）
│   ├── SyncStateStore.swift … 未 ack イベントと適用済みの印の永続化（台帳モデル2種）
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
- **即時永続化と復元**: リポジトリの変更操作はすべて操作のたびに `save()` する。起動時は `TripRepository.activeTrip()` で進行中 Trip を取得し、カウンター画面へ直接戻る（§1.4）。現在魚種は Trip の `currentSpeciesID` に永続化され、魚種切替（`setCurrentSpecies`）・+1 のたびに更新されるため、切替直後の再起動でも選択が復元される（レビュー 1-1 対応。§2.2 変更履歴参照）。フィールド未設定の場合のみ最後の有効 Hit から導出する
- **削除済み Trip の Hit の扱い**: `deleteTrip` は配下 Hit を一括削除しない（同期の収束を単純に保つため）。全釣行横断の集計・分析・書き出しは `allValidHits()` を経由し、削除済み Trip の Hit を除外する（レビュー 1-3 で責務を明記）
- **魚種マスタの削除**: 論理削除で候補から外れるが、レコードが残るため過去 Hit の表示名は常に解決できる（`speciesName(id:)`）。改名は ID 参照により全履歴へ自動反映される。プリセット再投入では、論理削除済みを含めて存在判定し、ユーザーが消した魚種を復活させない
- **分析原則**: 予測・断定・おすすめのための派生値（スコア等）はデータ構造に保存しない。保存するのは事実（時刻・魚種・条件）のみ

## 同期の設計（§3 の実装メモ）

- **経路**: 釣行データの主経路は WatchConnectivity。Watch は CloudKit に直接参加せず、iPhone 経由で iCloud に上がる（§3.1）
- **イベント**: レコード全体のスナップショット（DTO）を `transferUserInfo` で送る upsert 方式。差分イベントにしないことで到着順序への依存をなくす。リポジトリの変更は `onRecordChange` で `SyncCoordinator` に渡り、イベント化・送信・ack 管理は Coordinator が担う
- **マージ**: `RecordMerger` が `updatedAt` の最終更新優先で適用する。論理削除も通常のスナップショットとして扱うため、「削除 vs 編集」は特別扱いなしに newer-wins で収束する（§3.5）。終了済み Trip への Hit 追加（事後修正）も独立レコードとしてそのまま適用され、Trip が active に戻ることはない
- **ack**: 受信側は適用済みレコードの印（recordID → updatedAt）を累積 ack として `updateApplicationContext` で返す。送信側は `SyncOutbox` で未 ack を保持し、未同期の可視化と再送に使う。イベントはレコード単位で合体（最新スナップショットのみ保持）される
- **再起動耐性（レビュー 2-1）**: 未 ack イベントと適用済みの印は `SyncStateStore` に永続化し、起動時に復元する。「ack を受け取るまで送信側に残る」不変条件は再起動を跨いで保たれる
- **ack の剪定（レビュー 2-2）**: 送信側は各イベントに保留中レコード集合を載せ、受信側は ack の印をその集合との積集合に絞る。申告がない場合は上限（新しい順に1000件）付き。公開に失敗した場合は握りつぶさず、縮小 ack（100件）で再送を試みる
- **回復時の自動再送（レビュー 2-3）**: セッションのアクティベーション完了・到達可能性の回復を transport の `onActivated` で通知し、Coordinator が未 ack を自動再送する。未アクティブの間に捨てられた送信はこの経路で回復する
- **エコー防止**: 受信マージはリポジトリを経由せずコンテキストへ直接適用するため、受信が新たな送信イベントを生むことはない

## 次に作るもの（後続フェーズ）

1. **Watch UI / iPhone UI**: 画面コードは各プラットフォームのアプリターゲット側（本パッケージには入れない）。WCS の delegate コールバックが別キューで来るため、UI フェーズでは `SyncCoordinator` の呼び出しをリポジトリのコンテキスト（メイン）へ寄せるディスパッチをアプリ側で用意する
2. **潮汐パーサ**: 気象庁データの取得・パースと TideCache（本パッケージには当日スナップショット型のみ。キャッシュ実体は iPhone 側で管理）

## 設定配信（フェーズA残作業で実装済み）

- **モデル**: `AppSettings`（Domain）は値型の Codable DTO（上限既定値・夜間モード・魚種の並び順）。SwiftData のモデルではないため、スキーマ版は上げていない
- **経路**: `AppSettingsChannel`（Sync）が applicationContext で運ぶ。ack と同じ辞書にキーを分けて併載し、片方の更新がもう片方を消さないよう `WatchConnectivityTransport` が直近の両値を保持して送り直す
- **解決規則**: Watch 側の優先順位（配信 > 端末ローカル）は `TripStartDefaults`（Domain）の純関数に集約し、テストで固定している。開始種別の既定（前回種別の引き継ぎ）も同所
- **座標の妥当性**: 開始時 GPS（M7b）の fix 判定は `CoordinateCapture`（Domain）。精度の悪い fix と (0, 0) のダミーは記録しない

## 課金（フェーズB-1 で実装済み。技術設計書 §5）

- **判定ロジック**: `EntitlementService`（Domain）は純ロジック。入力は購入済みサブスクリプション（`PurchasedSubscription`）と初回起動日だけで、合成は max方式（解放期間中は max（購入プラン, プロ解放）、終了後は購入プラン or フリー。2026-12-10 決定変更、§5.3）。StoreKit の読み取りは iPhone 側 `SubscriptionManager` の責務で、本パッケージは StoreKit に依存しない
- **初月解放**: StoreKit のトライアルは使わず、`FirstLaunchStore` が初回起動日を端末ローカル＋ iCloud Key-Value Store に保持し、30日間プロを解放する。解決規則は「両方にあれば古い方を正とし、欠けた側へ補う」（再インストールによるリセット抑止。完全な防止は不可能で、§8 リスク1として許容）。`EntitlementState` は `AppSettings` と同じ値型 DTO のためスキーマ版は上げていない
- **機能ゲート**: `FeatureGate`（Domain）に制限を集約（フリー: 魚種は本命1種のみ／履歴30日／上限・夜間はスタンダード以上／分析・サイズ・CSV はプロのみ）。降格時もデータは消さず、表示側でロックする
- **Watch への配信**: 判定結果（`EntitlementState`）は `EntitlementChannel`（Sync）が applicationContext で運ぶ（ack・設定とキーを分けて併載）。Watch は StoreKit を一切叩かない

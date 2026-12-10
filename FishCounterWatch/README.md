# FishCounterWatch（アプリ本体）

釣りカウンターアプリの Xcode プロジェクト。アプリ名は **FishCounterWatch を仮置き**
（要件定義の第1候補「Fish Counter Watch」。App Store Connect 登録時に空き確認して最終確定する）。

- 対応: iOS 26 / watchOS 26（Apple Watch Series 8 前提。ダブルタップ非依存、タップのみ）
- 依存: ローカル Swift Package `../FishingCore`（モデル・保存・同期）のみ

## 構成

```
FishCounterWatch.xcodeproj     … iOS + watchOS の2ターゲット（ファイル同期グループ方式）
Shared/                        … 両ターゲット共通の土台
├── AppModel.swift             … 土台の所有者（下記「所有構造」参照）。設定配信の配線も持つ
├── MainQueueSyncTransport.swift … WCSession のコールバックをメインキューへ寄せるアダプタ
├── AppSettingsSync.swift      … 設定キー集約と、配信設定の受け皿（DeliveredSettings）
├── DesignTokens.swift         … カラートークン（visual-design-v1 / プロトタイプ準拠）
├── NightMode.swift            … 夜間モード設定（Watch は配信値優先、ローカルはフォールバック）
└── Haptics.swift              … 振動ポリシー（watchOS のみ）
iOS/                           … iPhone アプリ（4タブ：ホーム／履歴／分析／設定）
├── FishCounterWatchApp.swift
├── ContentView.swift          … 4タブのルート（PhoneModel を生成して配る）
├── PhoneModel.swift           … iPhone の ViewModel（リポジトリ経由で読み書き）
├── PhoneSupport.swift         … 設定キー・日付整形（釣行 TZ 基準）
├── PhoneDesign.swift          … iPhone 用パレット・横バー（単色フラット）
└── Views/                     … ホーム（進行中ミラー）/ 履歴一覧・手動記録 / 釣行詳細（事後修正）/ 分析（基本集計）/ 設定（魚種マスタ等）
Watch/                         … Apple Watch アプリ
├── FishCounterWatchWatchApp.swift
├── WatchRootView.swift        … 画面の出し分け（状態機械）
├── WatchSessionModel.swift    … Watch の ViewModel（リポジトリ経由で読み書き）
├── WatchLocationProvider.swift … 開始時 GPS の1回取得（CoreLocation。許可・妥当性判定つき）
└── Views/                     … W1（位置情報の説明シート含む）/ W1B・W3（魚種リスト）/ W2 / W4 / W5
```

## 所有構造（レビュー N-1 への対応）

`SyncCoordinator` はリポジトリと transport から `[weak self]` で参照されるため、
**保持し続けるのはアプリ側の責務**で、保持を外すと同期が無音で止まる。

- 所有者は `Shared/AppModel` に一本化する。App 構造体が `@State` で保持し
  （アプリ終了まで生存）、AppModel が container / repository / syncCoordinator を
  強参照で保持する
- 画面側は AppModel を environment で借りるだけ。Coordinator を自前で作らない
- FishingCore 側の `SyncCoordinator` のクラス doc にも保持必須の旨を明記済み

## ビルド確認

CI（GitHub Actions、macos-15＋最新 Xcode）で次を確認している:

- FishingCore のテスト（xcodebuild test、全件）
- iOS アプリのビルド（`xcodebuild build`、generic/platform=iOS、署名なし）
- watchOS アプリのビルド（同上、generic/platform=watchOS）

## 残っている課題（フェーズA仕上げ時点）

- **GPS の自動記録（M7b）**: 実装済み。Watch の釣行開始時に1回取得し、取れたら
  `updateTripCoordinates` で後追い保存する。許可は初回開始時に W1 の説明シートを
  出してから OS に求め、拒否・失敗でも座標なしで開始できる。座標は端末内のみ
- **設定の iPhone → Watch 配信**: 実装済み。上限既定値・夜間モード・魚種の
  並び順を `AppSettings` として applicationContext で配信し、Watch の W1
  初期値・リスト並び・夜間判定に効かせる（解決規則は FishingCore の
  `TripStartDefaults`）。設定画面のフッターにも Watch へ反映される旨を明記
- **釣行種別の既定**: 実装済み。Watch 開始時は前回使った種別を引き継ぎ、
  初回のみ船。変更は iPhone の履歴詳細から従来どおり可能
- **魚種プリセットの投入は iPhone 側のみ**（フェーズA-2で対処済み）: プリセット投入は
  `AppModel.seedSpeciesIfNeeded()` を `#if os(iOS)` で囲み、Watch 側では無効化した。
  Watch へは同期で同じ ID の魚種が届くため、同名・別 ID の重複は起きない。
  Watch 単体で先に起動した場合は候補が空になるが、魚種リストと W1 に
  「iPhoneでアプリを開くと魚種が届きます」旨の案内を出す（フェーズA仕上げで追加）
- **アプリアイコン**: iOS 側は仮アイコン（提出時は正案 A の 1024px PNG に差し替え）。
  Watch 側のアイコンは未設定
- **W0 コンプリケーション**: 実装済み（フェーズB、2026-12-10）。Widget Extension
  （`Widget/`、ターゲット `FishCounterWidget`）が Watch アプリに埋め込まれる。
  表示値の決定は FishingCore の `ComplicationDisplay`、共有は App Group
  （`group.com.kakihara1124.fishcounterwatch`）の UserDefaults に置く
  表示値スナップショット JSON。Watch アプリが釣行データの変化のたびに
  `Shared/ComplicationSnapshotWriter` で書き直し、WidgetKit リロードを要求する。
  **未実効化の注意**: App Group は開発者登録後の自動署名でプロビジョニングに
  含まれて初めて端末上で共有される。現状の CI（署名なし）ビルドでは
  entitlements の宣言とコードは揃っているが、実機での共有は未確認であり、
  その状態では Widget はフォールバック表示（0匹）になる。これを「動いた」とは
  言わない。承認後の操作: ①Xcode の Signing & Capabilities で Watch アプリと
  Widget の両ターゲットに App Groups を有効化し、グループ
  `group.com.kakihara1124.fishcounterwatch` を選択（自動署名が App ID へ登録する）
  ②実機で釣行を開始し、文字盤で現在魚種の数が変わることを確認する
- **全データ削除**: 実装済み（フェーズB、2026-12-10）。設定の「全データを削除」
  （ページ内2段階確認）。釣行・ヒット・場所・魚種を論理削除し、削除
  スナップショットを同期で Watch へ伝播させる。初回起動日と課金状態は
  消さない。魚種は削除後に初期プリセットを再投入する（候補が空で詰まらないため）
- **共有・書き出し**: 実装済み（フェーズB、2026-12-10）。釣行詳細から
  釣果レポート画像を作成・共有できる。CSV は Pro のみ、JSON 全データ
  書き出しは全プラン可（設定のデータ欄）。座標は画像・CSV・JSON の
  いずれにも含めない
- **夜間モードの自動判定**: 18:00〜06:00 の時刻ベース近似のまま（日没連動は
  未対応。フェーズAレビュー 中-3 として記録済み）

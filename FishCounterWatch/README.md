# FishCounterWatch（アプリ本体）

釣りカウンターアプリの Xcode プロジェクト。アプリ名は **FishCounterWatch を仮置き**
（要件定義の第1候補「Fish Counter Watch」。App Store Connect 登録時に空き確認して最終確定する）。

- 対応: iOS 26 / watchOS 26（Apple Watch Series 8 前提。ダブルタップ非依存、タップのみ）
- 依存: ローカル Swift Package `../FishingCore`（モデル・保存・同期）のみ

## 構成

```
FishCounterWatch.xcodeproj     … iOS + watchOS の2ターゲット（ファイル同期グループ方式）
Shared/                        … 両ターゲット共通の土台
├── AppModel.swift             … 土台の所有者（下記「所有構造」参照）
├── MainQueueSyncTransport.swift … WCSession のコールバックをメインキューへ寄せるアダプタ
├── DesignTokens.swift         … カラートークン（visual-design-v1 / プロトタイプ準拠）
├── NightMode.swift            … 夜間モード設定（当面は端末ローカル）
└── Haptics.swift              … 振動ポリシー（watchOS のみ）
iOS/                           … iPhone アプリ（画面は後続フェーズ。現状は土台確認のプレースホルダ）
Watch/                         … Apple Watch アプリ
├── FishCounterWatchWatchApp.swift
├── WatchRootView.swift        … 画面の出し分け（状態機械）
├── WatchSessionModel.swift    … Watch の ViewModel（リポジトリ経由で読み書き）
└── Views/                     … W1 / W1B・W3（魚種リスト）/ W2 / W4 / W5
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

## 残っている課題（フェーズA-1 時点）

- **GPS の自動記録**: 開始時の座標記録はリポジトリ側で対応済みだが、
  位置情報の許可フローを本フェーズでは入れていないため、Watch 開始時は
  座標なし（nil）で開始する
- **設定の iPhone → Watch 配信**: 夜間モード等の設定は当面 Watch ローカル。
  AppSettings モデルの追加（SchemaV2）と applicationContext 配信は後続フェーズ
- **魚種プリセットの両端末投入**: Watch / iPhone が同期前にそれぞれ投入すると
  同名・別 ID で重複しうる。名寄せの設計は後続フェーズで決める
- **釣行種別（船／堤防／管理釣り場）の選択**: Watch の W1 には種別選択を置かない
  設計のため、現状は船（.boat）固定で開始する。変更は iPhone 側の責務として後続で
- **アプリアイコン**: iOS 側は仮アイコン（提出時は正案 A の 1024px PNG に差し替え）。
  Watch 側のアイコンは未設定
- **W0 コンプリケーション**: IA 上の文字盤表示は未実装（別フェーズ）

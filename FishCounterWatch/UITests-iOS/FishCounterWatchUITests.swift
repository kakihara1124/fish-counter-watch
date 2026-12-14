import XCTest

/// iPhone アプリの画面確認用 UI テスト（screenshots ワークフロー専用）。
///
/// 起動引数 `-UITestSeed phoneDemo` でサンプルデータ（終了済み釣行4件＋
/// 進行中の釣行1件）を投入してから各タブを開き、スクリーンショットを
/// XCTAttachment として残す。ワークフロー側が xcresult から PNG を取り出す。
final class FishCounterWatchUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchSeeded() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            // 日本語字形（ヒラギノ角ゴ）で描画させるため、アプリの
            // 言語・ロケールを日本語に固定する。英語環境のままだと
            // 漢字が中国語フォント（PingFang 系）の字形で描画される。
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
            "-UITestSeed", "phoneDemo",
        ]
        app.launch()
        XCTAssertTrue(
            app.buttons["ホーム"].waitForExistence(timeout: 20),
            "タブバーが表示されませんでした"
        )
        return app
    }

    private func takeScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func test01HomeScreenshot() {
        let app = launchSeeded()
        XCTAssertTrue(app.navigationBars["ホーム"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-01-home")
    }

    func test02HistoryListScreenshot() {
        let app = launchSeeded()
        app.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-02-history-list")
    }

    func test03HistoryDetailScreenshot() {
        let app = launchSeeded()
        app.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 15))
        // 東京湾の釣行（3日前・船）の行を開く。
        // ※ NSPredicate を変数に保持して使い回すと Swift 6 の並行性検査で
        //   エラーになるため、各クエリの呼び出し位置で生成する。
        let cell = app.cells.containing(
            NSPredicate(format: "label CONTAINS %@", "東京湾")
        ).firstMatch
        if cell.waitForExistence(timeout: 10) {
            cell.tap()
        } else {
            let button = app.buttons.containing(
                NSPredicate(format: "label CONTAINS %@", "東京湾")
            ).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), "東京湾の釣行行が見つかりません")
            button.tap()
        }
        XCTAssertTrue(app.navigationBars["釣行詳細"].waitForExistence(timeout: 15))
        // 項目27: 釣行詳細に種別セグメント（船／堤防・岸／管理釣り場）は無く、
        // フィールド行は残っていること。
        XCTAssertFalse(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "種別")).firstMatch.exists,
            "釣行詳細に種別セグメントのラベルが残っています")
        XCTAssertFalse(app.buttons["管理釣り場"].exists,
                       "釣行詳細に種別セグメントの選択肢が残っています")
        XCTAssertFalse(app.buttons["堤防・岸"].exists,
                       "釣行詳細に種別セグメントの選択肢が残っています")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "フィールド")).firstMatch
                .waitForExistence(timeout: 10),
            "釣行詳細にフィールド行がありません")
        // 項目28: 場所は登録済み一覧から選ぶ仕組みを撤去し、場所名の
        // 直接入力に一本化した。「一覧から選ぶ」は無いこと。
        XCTAssertFalse(app.buttons["一覧から選ぶ"].exists,
                       "釣行詳細に「一覧から選ぶ」が残っています")
        XCTAssertFalse(app.buttons["新規入力"].exists,
                       "釣行詳細に「新規入力」が残っています")
        // 項目30: この釣行（東京湾）は場所が設定済みのため、入力欄ではなく
        // 設定済みの場所名が明示され、「変更する」から入力欄に戻れること。
        // 場所セクションは画面下寄りにあるため、「変更する」が階層に
        // 現れるまでスクロールする（「東京湾」の静的テキストは上部の
        // 共有カードにも出るため、それをスクロールの目安にすると
        // セクションへ届く前に止まってしまう。項目33で堅牢化）。
        let changeButton = app.buttons["変更する"]
        scrollUntilExists(app, changeButton)
        XCTAssertTrue(changeButton.waitForExistence(timeout: 10),
                      "場所の「変更する」ボタンがありません")
        let assignedName = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "東京湾")
        ).firstMatch
        XCTAssertTrue(assignedName.exists,
                      "設定済みの場所名が表示されていません")
        changeButton.tap()
        let placeField = app.textFields.matching(
            NSPredicate(format: "value CONTAINS %@ OR placeholderValue CONTAINS %@",
                        "東京湾", "場所名")
        ).firstMatch
        XCTAssertTrue(placeField.waitForExistence(timeout: 10),
                      "変更するを押しても場所名の入力欄が出ません")
        // 項目33: 編集中は入力欄と同じ行に「保存」と「キャンセル」が
        // 並ぶこと（マスタ画面の作法）。「キャンセル」で入力を破棄して
        // 設定済み表示に戻れること（やっぱりやめる）。
        XCTAssertTrue(app.buttons["保存"].waitForExistence(timeout: 10),
                      "編集中に「保存」が表示されません")
        let cancelButton = app.buttons["キャンセル"]
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 10),
                      "編集中に「キャンセル」が表示されません")
        takeScreenshot(app, name: "ios-25-place-editing")
        // 入力を実際に変えてからキャンセルし、変更が破棄されて元の
        // 名前に戻ることまで確かめる（レビュー中-1: 無変更キャンセルでは
        // 破棄処理が無検証になるため）。
        placeField.tap()
        placeField.typeText("X")
        cancelButton.tap()
        XCTAssertTrue(app.buttons["変更する"].waitForExistence(timeout: 10),
                      "キャンセルしても設定済み表示に戻りません")
        XCTAssertFalse(placeField.exists,
                       "キャンセル後も場所名の入力欄が残っています")
        let restoredName = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "東京湾")
        ).firstMatch
        XCTAssertTrue(restoredName.waitForExistence(timeout: 10),
                      "キャンセル後に元の場所名（東京湾）に戻っていません")
        takeScreenshot(app, name: "ios-03-history-detail")
    }

    func test04AnalysisScreenshot() {
        let app = launchSeeded()
        app.buttons["分析"].tap()
        XCTAssertTrue(app.navigationBars["分析"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-04-analysis")
    }

    func test05SettingsScreenshot() {
        let app = launchSeeded()
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-05-settings")
    }

    /// 設定の「全データ削除」導線（ページ内2段階確認の2段目）を撮影する。
    /// 実際の削除は実行しない（確認画面の表示まで）。
    func test06SettingsDeleteAllConfirmScreenshot() {
        let app = launchSeeded()
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 15))
        let deleteButton = app.buttons["全データを削除"]
        for _ in 0..<15 where !deleteButton.exists {
            app.swipeUp()
        }
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 10), "全データを削除ボタンが見つかりません")
        deleteButton.tap()
        XCTAssertTrue(
            app.buttons["本当に全データを削除する"].waitForExistence(timeout: 10),
            "2段階確認（本当に削除する）が表示されませんでした"
        )
        takeScreenshot(app, name: "ios-06-settings-delete-all-confirm")
    }

    /// 釣行詳細の共有レポートプレビューを撮影する。
    func test07HistoryDetailShareScreenshot() {
        let app = launchSeeded()
        app.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 15))
        let cell = app.cells.containing(
            NSPredicate(format: "label CONTAINS %@", "東京湾")
        ).firstMatch
        if cell.waitForExistence(timeout: 10) {
            cell.tap()
        } else {
            let button = app.buttons.containing(
                NSPredicate(format: "label CONTAINS %@", "東京湾")
            ).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), "東京湾の釣行行が見つかりません")
            button.tap()
        }
        XCTAssertTrue(app.navigationBars["釣行詳細"].waitForExistence(timeout: 15))
        let shareHeader = app.staticTexts["釣果の共有"]
        for _ in 0..<4 where !shareHeader.exists {
            app.swipeUp()
        }
        XCTAssertTrue(shareHeader.waitForExistence(timeout: 10), "釣果の共有セクションが見つかりません")
        takeScreenshot(app, name: "ios-07-history-detail-share")
    }

    /// 設定のプラン欄: 「購入を復元」と「サブスクリプションの管理」が
    /// 無反応に見えないことを確認する（実機フィードバック項目24）。
    ///
    /// 復元は結果（復元した／見つからない／確認できない）のいずれかが
    /// 必ずメッセージとして出ること。管理は、シートが開くか、開けない
    /// 旨のメッセージが出るかのどちらかになること。
    /// ※ StoreKit テスト環境（.storekit 設定）での確認であり、実購入の
    ///   復元そのものは App Store Connect の商品登録後に別途検証する。
    func test08SettingsPlanButtons() {
        let app = launchSeeded()
        // StoreKit のサインインシートはアプリ外プロセスが表示するため、
        // 通常の要素クエリでは届かない。割り込みモニタで受けて閉じる。
        addUIInterruptionMonitor(withDescription: "StoreKit サインイン") { alert in
            let cancel = alert.buttons["Cancel"]
            if cancel.exists {
                cancel.tap()
                return true
            }
            return false
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 15))

        let restoreButton = app.buttons["購入を復元"]
        for _ in 0..<12 where !restoreButton.exists {
            app.swipeUp()
        }
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 10), "購入を復元ボタンが見つかりません")
        takeScreenshot(app, name: "ios-13-plan-section")

        restoreButton.tap()
        let restoreResults = [
            "購入を復元しました。",
            "復元できる購入が見つかりませんでした。",
            "復元を確認できませんでした。通信環境を確認してもう一度お試しください。",
        ]
        // AppStore.sync() は環境により Apple Account のサインインシートを
        // 先に出す（シミュレータで実測）。その場合はキャンセルで閉じて
        // 結果表示に進ませる。
        var restoreShown = false
        for _ in 0..<40 where !restoreShown {
            restoreShown = restoreResults.contains { app.staticTexts[$0].exists }
            if !restoreShown {
                // アプリ内に出る場合と SpringBoard 側に出る場合の両方を見る。
                let cancel = app.buttons["Cancel"]
                if cancel.exists {
                    cancel.tap()
                } else if springboard.buttons["Cancel"].exists {
                    springboard.buttons["Cancel"].tap()
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        takeScreenshot(app, name: "ios-14-plan-restore-result")
        XCTAssertTrue(restoreShown, "復元の結果メッセージが表示されませんでした")

        let manageButton = app.buttons["サブスクリプションの管理"]
        for _ in 0..<4 where !manageButton.exists {
            app.swipeUp()
        }
        XCTAssertTrue(manageButton.waitForExistence(timeout: 10), "サブスクリプションの管理ボタンが見つかりません")
        manageButton.tap()
        let manageFallback = app.staticTexts["サブスクリプションの管理画面を開けませんでした。App Store アプリの「サブスクリプション」からも確認・解約できます。"]
        var manageResponded = false
        for _ in 0..<40 where !manageResponded {
            manageResponded = manageFallback.exists || app.sheets.firstMatch.exists
            if !manageResponded {
                // 管理でもサインインシートが出る場合はキャンセルで閉じる
                // （閉じれば API が失敗し、代替案内の表示に進む）。
                let cancel = app.buttons["Cancel"]
                if cancel.exists {
                    cancel.tap()
                } else if springboard.buttons["Cancel"].exists {
                    springboard.buttons["Cancel"].tap()
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        takeScreenshot(app, name: "ios-15-plan-manage-result")
        XCTAssertTrue(manageResponded, "管理シートも、開けない旨のメッセージも表示されませんでした")
    }

    /// ホーム画面でのアプリアイコンの見え方を確認する
    /// （夜の海版アイコンへの差し替え確認用）。
    /// SpringBoard に戻り、アイコンが見えるページまで送ってから撮影する。
    func test09AppIconHomeScreen() {
        _ = launchSeeded()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        _ = springboard.wait(for: .runningForeground, timeout: 10)
        // ホーム画面の表示名は CFBundleDisplayName の「釣果カウンター」。
        let icon = springboard.icons.containing(
            NSPredicate(format: "label CONTAINS %@", "釣果")
        ).firstMatch
        for _ in 0..<4 where !icon.exists {
            springboard.swipeLeft()
            Thread.sleep(forTimeInterval: 0.5)
        }
        // 成否にかかわらずホーム画面の証跡を残す（assert より前に撮影）。
        let attachment = XCTAttachment(screenshot: springboard.screenshot())
        attachment.name = "ios-16-home-screen-icon"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(icon.exists, "ホーム画面にアプリアイコンが見つかりません")
    }

    /// 共有シートが開いたかを、アクティビティ一覧の要素で判定する。
    private func waitForShareSheet(_ app: XCUIApplication, timeoutLoops: Int = 20) -> Bool {
        for _ in 0..<timeoutLoops {
            if app.buttons["コピー"].exists
                || app.buttons["画像を保存"].exists
                || app.cells["コピー"].exists
                || app.sheets.firstMatch.exists {
                return true
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    /// 釣行詳細の共有レポート導線（実機フィードバック: 「レポート画像を
    /// 作成」を押しても反応がない）。
    ///
    /// 修正前は「作成→共有行が増える」2段階で、作成を押しても画面が
    /// 変わらず無反応に見えた。修正後は1ボタン「レポート画像を共有」を
    /// 押すと、その場で共有シートが開くことを確認する。
    func test10HistoryDetailShareFlow() {
        let app = launchSeeded()
        app.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 15))
        let cell = app.cells.containing(
            NSPredicate(format: "label CONTAINS %@", "東京湾")
        ).firstMatch
        if cell.waitForExistence(timeout: 10) {
            cell.tap()
        } else {
            let button = app.buttons.containing(
                NSPredicate(format: "label CONTAINS %@", "東京湾")
            ).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), "東京湾の釣行行が見つかりません")
            button.tap()
        }
        XCTAssertTrue(app.navigationBars["釣行詳細"].waitForExistence(timeout: 15))

        let shareButton = app.buttons["レポート画像を共有"]
        for _ in 0..<6 where !shareButton.exists {
            app.swipeUp()
        }
        XCTAssertTrue(shareButton.waitForExistence(timeout: 10), "レポート画像を共有ボタンが見つかりません")
        takeScreenshot(app, name: "ios-17-share-section")
        shareButton.tap()
        let sheetShown = waitForShareSheet(app)
        takeScreenshot(app, name: "ios-18-share-sheet-direct")
        XCTAssertTrue(sheetShown, "共有ボタンを押しても共有シートが開きませんでした")
    }

    /// 設定の JSON 書き出し（レポート共有と同型の「押しても反応ない」
    /// 症状がないことの確認）。書き出しを押すと共有シートが開き、
    /// 閉じた後に再共有用の「JSONを共有」行も残ること。
    func test11SettingsJSONExportShare() {
        let app = launchSeeded()
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 15))
        let exportButton = app.buttons["全データを書き出す（JSON）"]
        for _ in 0..<15 where !exportButton.exists {
            app.swipeUp()
        }
        XCTAssertTrue(exportButton.waitForExistence(timeout: 10), "JSON書き出しボタンが見つかりません")
        exportButton.tap()
        let sheetShown = waitForShareSheet(app)
        takeScreenshot(app, name: "ios-20-json-export-sheet")
        XCTAssertTrue(sheetShown, "JSON書き出しを押しても共有シートが開きませんでした")
        // シートを閉じて、再共有の行があることを確認する。
        let closeButton = app.buttons["閉じる"]
        if closeButton.exists {
            closeButton.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        }
        let shareRow = app.buttons["JSONを共有"]
        for _ in 0..<4 where !shareRow.exists {
            app.swipeUp()
        }
        XCTAssertTrue(shareRow.waitForExistence(timeout: 10), "JSONを共有の行が表示されませんでした")
        takeScreenshot(app, name: "ios-21-json-share-row")
    }

    /// 詳細を開く共通手順（履歴タブ→行タップ→詳細）。
    private func openDetail(_ app: XCUIApplication, cellLabel: String) {
        app.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 15))
        let cell = app.cells.containing(
            NSPredicate(format: "label CONTAINS %@", cellLabel)
        ).firstMatch
        if cell.waitForExistence(timeout: 10) {
            cell.tap()
        } else {
            let button = app.buttons.containing(
                NSPredicate(format: "label CONTAINS %@", cellLabel)
            ).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), "\(cellLabel) の釣行行が見つかりません")
            button.tap()
        }
        XCTAssertTrue(app.navigationBars["釣行詳細"].waitForExistence(timeout: 15))
    }

    private func scrollUntilExists(_ app: XCUIApplication, _ element: XCUIElement, maxSwipes: Int = 10) {
        for _ in 0..<maxSwipes where !element.exists {
            app.swipeUp()
        }
    }

    /// 項目29 の方針変更（2026-12-14、ユーザー決定）: 釣行詳細の
    /// 「ヒットを追加」機能は、直して残すのではなく機能自体を削除した。
    /// 詳細にヒット追加の導線が存在しないことと、既存ヒットの事後編集
    /// （この画面の本筋）が残っていることを固定する回帰テスト。
    func test12NoAddHitEntryInDetail() {
        let app = launchSeeded()
        openDetail(app, cellLabel: "東京湾")

        // ヒット記録セクション自体は存在する（既存ヒットの表示・編集は残る）。
        let header = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "ヒット記録")
        ).firstMatch
        scrollUntilExists(app, header)
        XCTAssertTrue(header.waitForExistence(timeout: 10), "ヒット記録セクションが見つかりません")

        // 画面をひと通りスクロールしても「ヒットを追加」導線が出てこないこと。
        let addButton = app.buttons["ヒットを追加"]
        for _ in 0..<6 where !addButton.exists {
            app.swipeUp()
        }
        XCTAssertFalse(addButton.exists, "「ヒットを追加」ボタンが残っています（項目29で削除決定）")
        XCTAssertFalse(app.buttons["追加する"].exists, "ヒット追加フォームのボタンが残っています")
        takeScreenshot(app, name: "ios-22-detail-no-add-hit")
    }

    /// 項目30 の再現・回帰テスト: 釣行詳細の場所セクションで、場所名を
    /// 入力して「設定」を押すと場所が設定され、設定済みの状態が
    /// 画面ではっきり分かること。
    func test13SetPlaceNameInDetail() {
        let app = launchSeeded()
        // 場所未設定の釣行（14日前・メバルを含む行）を開く。
        openDetail(app, cellLabel: "メバル")

        let placeField = app.textFields.matching(
            NSPredicate(format: "placeholderValue CONTAINS %@", "場所名")
        ).firstMatch
        scrollUntilExists(app, placeField)
        XCTAssertTrue(placeField.waitForExistence(timeout: 10), "場所名の入力欄が見つかりません")
        placeField.tap()
        placeField.typeText("Jaws")

        // 「設定」はタブバーのタブにもあるため、リスト内のボタンに
        // 絞って探す（素の app.buttons では複数マッチしてタップできない。
        // 項目33で堅牢化）。
        let setButtonInTable = app.tables.buttons["設定"].firstMatch
        let setButton = setButtonInTable.exists
            ? setButtonInTable
            : app.collectionViews.buttons["設定"].firstMatch
        XCTAssertTrue(setButton.waitForExistence(timeout: 10), "設定ボタンが見つかりません")
        setButton.tap()

        // 設定済みの状態が明示されること（設定済み表示＋未設定に戻す導線）。
        let setState = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Jaws")
        ).firstMatch
        XCTAssertTrue(setState.waitForExistence(timeout: 10), "設定した場所名が画面に表示されません")
        XCTAssertTrue(
            app.buttons["未設定に戻す"].waitForExistence(timeout: 10),
            "設定後に「未設定に戻す」が表示されません")
        takeScreenshot(app, name: "ios-24-place-set")
    }

    /// 項目33 の回帰テスト: 設定済みの場所名を「変更する」から書き換えて
    /// 「保存」すると、新しい名前の設定済み表示になること。最後に種データ
    /// の名前（東京湾）へ戻し、他のテストへ影響を残さない。
    func test14ChangePlaceNameInDetail() {
        let app = launchSeeded()
        openDetail(app, cellLabel: "東京湾")

        renamePlace(app, from: "東京湾", to: "相模湾")
        let newName = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "相模湾")
        ).firstMatch
        XCTAssertTrue(newName.waitForExistence(timeout: 10),
                      "変更した場所名が表示されません")
        takeScreenshot(app, name: "ios-26-place-changed")

        // 種データを元に戻す。
        renamePlace(app, from: "相模湾", to: "東京湾")
        let restored = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "東京湾")
        ).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 10),
                      "場所名を東京湾へ戻せませんでした")
    }

    /// 初回案内（オンボーディング）と使い方ガイドの確認。
    ///
    /// `-OnboardingPreview` で完了済みでも案内を強制表示し、ページ送り→
    /// 「はじめる」でタブバーが出ることまでを通す。続けて設定タブから
    /// 「使い方ガイド」を開き、見出しが見えることを確認する。
    func test15OnboardingAndGuide() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
            "-UITestSeed", "phoneDemo",
            "-OnboardingPreview",
        ]
        app.launch()

        // 1ページ目（価値説明）の見出し。
        let firstTitle = app.staticTexts["魚が上がった瞬間に数える"]
        XCTAssertTrue(firstTitle.waitForExistence(timeout: 20),
                      "オンボーディング1ページ目の見出しが表示されません")
        takeScreenshot(app, name: "ios-27-onboarding-1")

        // ページ送り: 2ページ目（Watch連携）→ 3ページ目（プラン説明）。
        app.swipeLeft()
        let secondTitle = app.staticTexts["釣行は Watch で始める"]
        XCTAssertTrue(secondTitle.waitForExistence(timeout: 10),
                      "オンボーディング2ページ目へ送れません")
        takeScreenshot(app, name: "ios-28-onboarding-2")

        app.swipeLeft()
        let thirdTitle = app.staticTexts["全員プロでスタート"]
        XCTAssertTrue(thirdTitle.waitForExistence(timeout: 10),
                      "オンボーディング3ページ目へ送れません")
        takeScreenshot(app, name: "ios-29-onboarding-3")

        // 「はじめる」でタブバーが出る。
        let startButton = app.buttons["はじめる"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 10),
                      "「はじめる」ボタンが表示されません")
        startButton.tap()
        XCTAssertTrue(app.buttons["ホーム"].waitForExistence(timeout: 15),
                      "「はじめる」を押してもタブバーが出ません")

        // 設定タブ → 使い方ガイド。
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 15))
        let guideLink = app.buttons["使い方ガイド"]
        XCTAssertTrue(guideLink.waitForExistence(timeout: 10),
                      "設定に「使い方ガイド」の導線がありません")
        guideLink.tap()
        XCTAssertTrue(app.navigationBars["使い方ガイド"].waitForExistence(timeout: 15),
                      "使い方ガイドが開きません")
        XCTAssertTrue(
            app.staticTexts["このアプリでできること"].waitForExistence(timeout: 10),
            "使い方ガイドの見出しが表示されません")
        takeScreenshot(app, name: "ios-30-guide")
    }

    /// 設定済みの場所名を「変更する」→ 全文を書き換え →「保存」で
    /// 変更する一連の操作（test14 用）。
    private func renamePlace(_ app: XCUIApplication, from current: String, to newName: String) {
        let changeButton = app.buttons["変更する"]
        scrollUntilExists(app, changeButton)
        XCTAssertTrue(changeButton.waitForExistence(timeout: 10),
                      "「変更する」が見つかりません")
        changeButton.tap()

        let placeField = app.textFields.matching(
            NSPredicate(format: "value CONTAINS %@ OR placeholderValue CONTAINS %@",
                        current, "場所名")
        ).firstMatch
        XCTAssertTrue(placeField.waitForExistence(timeout: 10),
                      "場所名の入力欄が出ません")
        placeField.tap()
        // 全選択してから入力し、選択範囲ごと新しい名前へ置き換える
        // （レビュー中-2: delete キーの連打回数を文字数に依存させない）。
        placeField.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        placeField.typeText(newName)

        let saveButton = app.buttons["保存"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 10),
                      "「保存」が見つかりません")
        saveButton.tap()
    }

    /// 項目34（項目31の拡大表示への追加要望、2026-12-14）: タイドグラフの
    /// 拡大表示で、ピンチで時間軸を拡大・縮小できること。
    ///
    /// 項目35（2026-12-14）: 実機でピンチが効かない不具合の修正に合わせ、
    /// 本テストを強化した。従来はスクリーンショットの目視確認のみで、
    /// ピンチが発火しなくても通過してしまう問題があったため、Chart の
    /// accessibilityValue（表示幅・開始オフセットを時間数で公開）を読んで
    /// ピンチ前後の表示幅の変化を**数値で**アサートする。あわせて X 軸
    /// ラベルの集合がピンチ／パンで変わることも確認する。ピンチが
    /// 発火しなければ必ず失敗するテストになっている。
    ///
    /// スクロールは通常の swipeUp だと詳細ページの途中セクションを
    /// 飛び越えて要素が階層に現れないことがある（項目33で test03/test13
    /// にも同種の既存フレークが確認された）ため、小刻みなドラッグで
    /// 少しずつ送りながら探す。
    func test15TideZoomPinchScreenshot() {
        let app = launchSeeded()
        openDetail(app, cellLabel: "東京湾")

        // 潮汐グラフセクションまで送り、潮データの取得を待つ。
        let tideHeader = app.staticTexts["潮汐グラフ"]
        scrollGentlyUntilExists(app, tideHeader)
        XCTAssertTrue(tideHeader.waitForExistence(timeout: 10), "潮汐グラフの見出しが見つかりません")
        Thread.sleep(forTimeInterval: 3)

        let expandButton = app.buttons["グラフを拡大"]
        scrollGentlyUntilExists(app, expandButton, maxAttempts: 16)
        guard expandButton.waitForExistence(timeout: 10) else {
            // 潮データが取得できない環境では拡大ボタン自体が出ない。
            // その場合はセクションの状態が見える位置に戻して撮影し、
            // 画面の成立だけ確認して終える（StoreScreenshotTests
            // の潮汐グラフ撮影と同じ扱い）。
            scrollGentlyUpUntilExists(app, tideHeader)
            takeScreenshot(app, name: "ios-25-tide-zoom-unavailable")
            return
        }
        expandButton.tap()
        XCTAssertTrue(
            app.buttons["閉じる"].waitForExistence(timeout: 10),
            "タイドグラフの拡大表示が開けません")
        takeScreenshot(app, name: "ios-25-tide-zoom")

        // ピンチ／パンの対象はグラフ本体。
        let chart = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "tideZoomChart"))
            .firstMatch
        let target = chart.exists ? chart : app.windows.firstMatch

        // 初期状態（表示幅・開始オフセット・軸ラベル）を数値で取得する。
        let initial = tideZoomState(app)
        XCTAssertNotNil(
            initial,
            "タイドグラフの accessibilityValue（表示幅・開始）を読めません")
        let initialLabels = tideAxisLabels(app)
        guard let initial else { return }
        // 初期表示は従来幅（24時間範囲なら12時間幅・3時間刻み）。
        XCTAssertEqual(initial.lengthHours, 12, accuracy: 1.0,
                       "初期表示幅が想定と違います: \(initial)")

        // ピンチアウトで拡大 → 表示幅が数値で小さくなること。
        target.pinch(withScale: 2.5, velocity: 1.0)
        Thread.sleep(forTimeInterval: 1)
        takeScreenshot(app, name: "ios-26-tide-zoom-pinched-out")
        let zoomed = tideZoomState(app)
        XCTAssertNotNil(zoomed, "ピンチアウト後の表示幅を読めません")
        if let zoomed {
            XCTAssertLessThan(
                zoomed.lengthHours, initial.lengthHours - 1.0,
                "ピンチアウトで表示幅が小さくなっていません: "
                    + "\(initial.lengthHours) -> \(zoomed.lengthHours)")
        }
        let zoomedLabels = tideAxisLabels(app)
        // 軸ラベルが取得できない場合は無言でスキップせず失敗にする
        // （項目35レビュー小-4）。
        XCTAssertFalse(
            initialLabels.isEmpty,
            "初期表示の X 軸ラベルを取得できませんでした")
        XCTAssertFalse(
            zoomedLabels.isEmpty,
            "ピンチアウト後の X 軸ラベルを取得できませんでした")
        // 初期12時間幅=3時間刻み → 拡大後（約4.8時間幅）=1時間刻み。
        XCTAssertNotEqual(
            zoomedLabels, initialLabels,
            "ピンチアウトで X 軸ラベルの集合が変わっていません")

        // ピンチインで縮小 → 表示幅が広がること。XCUITest の合成ピンチは
        // ピンチアウト（scale 2.5 指定で実効約5倍）とピンチイン
        // （scale 0.4 指定で実効約0.4倍）で実効倍率が非対称なため、
        // 1往復で初期幅へ正確に戻ることはアサートしない（実測:
        // screenshots run 49214617143 で 12.0 → 2.3 → 5.6 時間）。
        // 初期表示への復帰はダブルタップのリセットで検証する。
        target.pinch(withScale: 0.4, velocity: -1.0)
        Thread.sleep(forTimeInterval: 1)
        takeScreenshot(app, name: "ios-27-tide-zoom-pinched-in")
        let restored = tideZoomState(app)
        XCTAssertNotNil(restored, "ピンチイン後の表示幅を読めません")
        guard let zoomed, let restored else { return }
        XCTAssertGreaterThan(
            restored.lengthHours, zoomed.lengthHours + 1.0,
            "ピンチインで表示幅が広がっていません: "
                + "\(zoomed.lengthHours) -> \(restored.lengthHours)")

        // ダブルタップで初期表示へリセットされること。
        target.doubleTap()
        Thread.sleep(forTimeInterval: 1)
        takeScreenshot(app, name: "ios-31-tide-zoom-reset")
        let reset = tideZoomState(app)
        XCTAssertNotNil(reset, "ダブルタップ後の表示幅を読めません")
        guard let reset else { return }
        XCTAssertEqual(
            reset.lengthHours, initial.lengthHours, accuracy: 1.0,
            "ダブルタップで初期表示幅へ戻っていません: "
                + "\(initial.lengthHours) -> \(reset.lengthHours)")
        XCTAssertEqual(
            reset.startHours, initial.startHours, accuracy: 1.0,
            "ダブルタップで初期表示位置へ戻っていません: "
                + "\(initial.startHours) -> \(reset.startHours)")

        // ドラッグでパン → 開始オフセットが早い時刻側へ動き、表示される
        // 時刻ラベルの集合が変わること（初期表示は範囲の末尾寄せなので、
        // 右スワイプ＝より早い時刻が見える方向へパンする）。
        let labelsBeforePan = tideAxisLabels(app)
        target.swipeRight()
        Thread.sleep(forTimeInterval: 1)
        takeScreenshot(app, name: "ios-28-tide-zoom-panned")
        let panned = tideZoomState(app)
        XCTAssertNotNil(panned, "パン後の開始オフセットを読めません")
        if let panned {
            XCTAssertLessThan(
                panned.startHours, reset.startHours - 0.5,
                "右スワイプのパンで開始位置が早まっていません: "
                    + "\(reset.startHours) -> \(panned.startHours)")
            XCTAssertEqual(
                panned.lengthHours, reset.lengthHours, accuracy: 0.6,
                "パンで表示幅が変わっています: "
                    + "\(reset.lengthHours) -> \(panned.lengthHours)")
        }
        let labelsAfterPan = tideAxisLabels(app)
        // 軸ラベルが取得できない場合は無言でスキップせず失敗にする
        // （項目35レビュー小-4）。
        XCTAssertFalse(
            labelsBeforePan.isEmpty,
            "パン前の X 軸ラベルを取得できませんでした")
        XCTAssertFalse(
            labelsAfterPan.isEmpty,
            "パン後の X 軸ラベルを取得できませんでした")
        XCTAssertNotEqual(
            labelsAfterPan, labelsBeforePan,
            "パンで表示される時刻ラベルの集合が変わっていません")
    }

    /// タイドグラフ拡大表示の現在のズーム状態を accessibilityValue
    /// から読む（項目35）。値は「表示幅 X.X時間 開始 Y.Y時間」形式で、
    /// 1つ目の数値が表示幅（時間）、2つ目が範囲開始からの開始
    /// オフセット（時間）。どの要素に値が載っても拾えるよう、
    /// 値を部分一致で探してから数値を抽出する。
    private func tideZoomState(
        _ app: XCUIApplication
    ) -> (lengthHours: Double, startHours: Double)? {
        let element = app.descendants(matching: .any)
            .matching(NSPredicate(format: "value CONTAINS %@", "表示幅"))
            .firstMatch
        guard element.waitForExistence(timeout: 5),
              let value = element.value as? String else { return nil }
        let numbers = value
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.")
                .inverted)
            .filter { !$0.isEmpty }
            .compactMap(Double.init)
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }

    /// X 軸の時刻ラベルの集合（項目35）。軸ラベルは短い時刻文字列
    /// なので、時刻らしい短いラベルを持つ要素を集める。ピンチ／パンで
    /// 表示ウィンドウが変われば集合も変わる。
    /// ラベルの書式はロケール依存で、CI シミュレータ（英語・24時間
    /// 表記）では「03」「08」のような数字のみになることが撮影画像で
    /// 実測された（screenshots run 49227052311 の ios-25/26）。
    /// 従来の照合（「時」／AM／PM のみ）では CI では常に空集合になり、
    /// 条件付きスキップに隠れて検証が機能していなかった
    /// （項目35レビュー小-4 の無言スキップ解消で顕在化）。
    /// 描画遅延の可能性に備え、空の間は最大約5秒リトライし、
    /// 最終的に空なら空集合を返す（呼び出し側のアサートで失敗になる。
    /// 無言スキップにはしない）。
    private func tideAxisLabels(_ app: XCUIApplication) -> Set<String> {
        for attempt in 0..<10 {
            let labels = collectTideAxisLabels(app)
            if !labels.isEmpty { return labels }
            if attempt < 9 { Thread.sleep(forTimeInterval: 0.5) }
        }
        return []
    }

    private func collectTideAxisLabels(
        _ app: XCUIApplication
    ) -> Set<String> {
        var labels: Set<String> = []
        // Charts の軸ラベルは staticText 型とは限らない（実測:
        // screenshots run 49231833801 でも staticTexts 経由では
        // 撮影画像に写っている軸ラベルが取得できなかった）ため、
        // 要素種別を限定せず全要素から短いラベルを集める。
        for element in app.descendants(matching: .any)
            .allElementsBoundByIndex {
            let label = element.label
            guard label.count <= 8 else { continue }
            if label.hasSuffix("時")
                || label.hasSuffix(" AM") || label.hasSuffix(" PM") {
                labels.insert(label)
            } else if let hour = Int(label), label.count <= 2,
                      (0...23).contains(hour),
                      label.allSatisfy(\.isNumber) {
                // 24時間表記の時刻のみラベル（「03」「08」等）。
                // この画面で数字のみの短い静的テキストは X 軸ラベル
                // だけ（Y 軸は「150 cm」形式、潮位表は「1:25」形式）。
                labels.insert(label)
            }
        }
        return labels
    }

    /// 小刻みなドラッグで少しずつスクロールしながら要素を探す
    /// （test15 用。通常の swipeUp は1回の移動量が大きく、詳細ページの
    /// 途中セクションを飛び越えてしまうことがあるため）。
    private func scrollGentlyUntilExists(
        _ app: XCUIApplication, _ element: XCUIElement, maxAttempts: Int = 24
    ) {
        let start = app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
        for _ in 0..<maxAttempts where !element.exists {
            start.press(forDuration: 0.1, thenDragTo: end)
        }
    }

    /// `scrollGentlyUntilExists` の上方向版（test15 の状態撮影用）。
    private func scrollGentlyUpUntilExists(
        _ app: XCUIApplication, _ element: XCUIElement, maxAttempts: Int = 24
    ) {
        let start = app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
        let end = app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        for _ in 0..<maxAttempts where !element.exists {
            start.press(forDuration: 0.1, thenDragTo: end)
        }
    }
}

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
            app.tabBars.firstMatch.waitForExistence(timeout: 20),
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
        app.tabBars.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-02-history-list")
    }

    func test03HistoryDetailScreenshot() {
        let app = launchSeeded()
        app.tabBars.buttons["履歴"].tap()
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
        takeScreenshot(app, name: "ios-03-history-detail")
    }

    func test04AnalysisScreenshot() {
        let app = launchSeeded()
        app.tabBars.buttons["分析"].tap()
        XCTAssertTrue(app.navigationBars["分析"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-04-analysis")
    }

    func test05SettingsScreenshot() {
        let app = launchSeeded()
        app.tabBars.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 15))
        takeScreenshot(app, name: "ios-05-settings")
    }

    /// 設定の「全データ削除」導線（ページ内2段階確認の2段目）を撮影する。
    /// 実際の削除は実行しない（確認画面の表示まで）。
    func test06SettingsDeleteAllConfirmScreenshot() {
        let app = launchSeeded()
        app.tabBars.buttons["設定"].tap()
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
        app.tabBars.buttons["履歴"].tap()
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
}

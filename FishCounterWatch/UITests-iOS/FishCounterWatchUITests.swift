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
        app.launchArguments += ["-UITestSeed", "phoneDemo"]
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
        let rowPredicate = NSPredicate(format: "label CONTAINS %@", "東京湾")
        let cell = app.cells.containing(rowPredicate).firstMatch
        let target: XCUIElement = cell.waitForExistence(timeout: 10)
            ? cell
            : app.buttons.containing(rowPredicate).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10), "東京湾の釣行行が見つかりません")
        target.tap()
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
}

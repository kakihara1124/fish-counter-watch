import XCTest

/// フォント比較案の撮影用 UI テスト（font-variants ワークフロー専用）。
///
/// 起動引数 `-UITestSeed phoneDemo -FontVariant <1|2|3>` で案を切り替え、
/// ホームと分析の2画面を案ごとに撮る。シードは冪等（起動ごとに釣行を
/// 入れ直す）ため、案が変わっても表示されるデータは同じになる。
///
/// 添付名は screenshots ワークフローの回収パターン
/// （`ios-<数字>-<名前>`）に合わせている。
final class FontVariantScreenshotTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func takeScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testFontVariantScreenshots() {
        let shots: [(variant: Int, home: String, analysis: String)] = [
            (1, "ios-11-font-v1-home", "ios-12-font-v1-analysis"),
            (2, "ios-13-font-v2-home", "ios-14-font-v2-analysis"),
            (3, "ios-15-font-v3-home", "ios-16-font-v3-analysis"),
        ]
        for shot in shots {
            let app = XCUIApplication()
            app.launchArguments += [
                "-UITestSeed", "phoneDemo",
                "-FontVariant", "\(shot.variant)",
            ]
            app.launch()
            XCTAssertTrue(
                app.tabBars.firstMatch.waitForExistence(timeout: 20),
                "タブバーが表示されませんでした（案\(shot.variant)）"
            )
            XCTAssertTrue(
                app.navigationBars["ホーム"].waitForExistence(timeout: 15),
                "ホームが表示されませんでした（案\(shot.variant)）"
            )
            takeScreenshot(app, name: shot.home)

            app.tabBars.buttons["分析"].tap()
            XCTAssertTrue(
                app.navigationBars["分析"].waitForExistence(timeout: 15),
                "分析が表示されませんでした（案\(shot.variant)）"
            )
            takeScreenshot(app, name: shot.analysis)

            app.terminate()
        }
    }
}

import XCTest

/// ストア掲載用スクリーンショットの追加撮影（store-screenshots ワークフロー専用）。
///
/// 既存の screenshots ワークフローと同じシード（phoneDemo）を使い、
/// 釣行詳細の「潮汐グラフ」（タイドグラフ＋ヒット時刻プロット）まで
/// スクロールした状態を撮影する。添付名は既存の回収パターン
/// （ios-<番号>-<名前>）に合わせる。
final class StoreScreenshotTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchSeeded() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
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

    /// 釣行詳細を開き、「潮汐グラフ」セクションが見える位置まで送って撮影する。
    /// 潮汐データが取得できない環境では理由表示になるが、その場合も
    /// 画面自体は成立するため撮影は行う（成否は見出しの存在で判定する）。
    func test01StoreTideGraphScreenshot() {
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

        let tideHeader = app.staticTexts["潮汐グラフ"]
        for _ in 0..<12 where !tideHeader.exists {
            app.swipeUp()
        }
        XCTAssertTrue(tideHeader.waitForExistence(timeout: 10), "潮汐グラフの見出しが見つかりません")
        // グラフ本体が見出しの下に収まるよう、少しだけ送る。
        app.swipeUp()
        // 潮汐データの取得（気象庁）が終わるまで少し待つ。
        Thread.sleep(forTimeInterval: 3)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "ios-30-tide-graph"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

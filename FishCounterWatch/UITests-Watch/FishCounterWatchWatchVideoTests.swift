import XCTest

/// Watch アプリの操作動画撮影専用 UI テスト（videos ワークフロー専用）。
///
/// 目的は合否ではなく「ユーザーが実機で触る前に操作の流れを動画で見る」こと。
/// そのため通常の UI テストと違い:
/// - 各操作の間に数秒の間（ま）を入れて、見ている人が追えるペースにする
/// - `continueAfterFailure = true` とし、途中のステップが不調でも
///   録画を止めずに最後まで進める（撮影できた範囲が成果物になる）
/// - 魚種リストの行タップは watchOS シミュレータで不安定なことが既知。
///   切替が決まらなかった場合は、アプリを再起動して進行中釣行の復元で
///   W2 に戻り（シードなし起動なので状態は保持される）、残りの流れを続ける
final class FishCounterWatchWatchVideoTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    private func launch(mode: String?) -> XCUIApplication {
        let app = XCUIApplication()
        if let mode {
            app.launchArguments += ["-UITestSeed", mode]
        }
        app.launch()
        return app
    }

    /// 動画として見せたい場面で足を止める。
    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// W2 の +1 ボタン（ラベルに「合計 N 匹」を含む全面ボタン）。
    private func plusOneButton(_ app: XCUIApplication, total: Int) -> XCUIElement {
        app.buttons.containing(
            NSPredicate(format: "label CONTAINS %@", "合計 \(total) 匹")
        ).firstMatch
    }

    /// +1 を押して合計が増えるのを待ち、しばらく見せる。増えなければ1回だけ押し直す。
    private func tapPlusOne(_ app: XCUIApplication, from before: Int, hold: TimeInterval = 2.5) {
        let button = plusOneButton(app, total: before)
        guard button.waitForExistence(timeout: 15) else { return }
        button.tap()
        if !plusOneButton(app, total: before + 1).waitForExistence(timeout: 4) {
            plusOneButton(app, total: before).tap()
            _ = plusOneButton(app, total: before + 1).waitForExistence(timeout: 4)
        }
        pause(hold)
    }

    /// W3 で魚種行を選ぶ。リストが落ち着くのを待ってから最大3回タップし、
    /// W2 に戻って魚種名が切り替わったかで成否を返す。
    private func trySwitchSpecies(_ app: XCUIApplication, name: String, total: Int) -> Bool {
        let row = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH %@", name)
        ).firstMatch
        guard row.waitForExistence(timeout: 10) else { return false }
        pause(1.5)
        for _ in 0..<3 {
            row.tap()
            if plusOneButton(app, total: total).waitForExistence(timeout: 2),
               app.staticTexts[name].exists {
                return true
            }
        }
        return plusOneButton(app, total: total).exists && app.staticTexts[name].exists
    }

    /// メインフロー: W1開始 → スタート → +1×3 → W3で魚種切替 → +1 → W4終了 → 確定して W1 へ。
    func testVideo01MainFlow() {
        var app = launch(mode: "watchStart")

        // W1（開始画面）を見せる。
        guard app.buttons["釣行スタート"].waitForExistence(timeout: 30) else { return }
        pause(3)
        app.buttons["釣行スタート"].tap()

        // W2 で +1 を3回。匹数が増えていく様子を見せる。
        guard plusOneButton(app, total: 0).waitForExistence(timeout: 20) else { return }
        pause(2)
        tapPlusOne(app, from: 0)
        tapPlusOne(app, from: 1)
        tapPlusOne(app, from: 2)

        // W3（魚種リスト）を開いて見せ、アジへ切り替える。
        app.buttons["魚種"].tap()
        if app.staticTexts["魚種を切替"].waitForExistence(timeout: 15) {
            pause(3)
            let switched = trySwitchSpecies(app, name: "アジ", total: 3)
            if switched {
                pause(2)
                // 切り替えた魚種で +1（合計4匹）。
                tapPlusOne(app, from: 3)
            } else {
                // 切替が決まらなかった場合の代替: アプリを再起動すると
                // 進行中の釣行が復元されて W2 に直接戻る（シードなし起動）。
                app.terminate()
                app = launch(mode: nil)
                _ = plusOneButton(app, total: 3).waitForExistence(timeout: 20)
                pause(2)
            }
        }

        // W4（終了確認）を見せてから確定し、サマリー（W4B）を見せて W1 に戻る。
        app.buttons["終了"].tap()
        let confirm = app.buttons["確定して終了"]
        if !confirm.waitForExistence(timeout: 4) {
            app.buttons["終了"].tap()
        }
        guard confirm.waitForExistence(timeout: 15) else { return }
        pause(3)
        confirm.tap()
        let done = app.buttons["完了"]
        if done.waitForExistence(timeout: 10) {
            pause(3)
            done.tap()
        }
        _ = app.buttons["釣行スタート"].waitForExistence(timeout: 15)
        pause(3)
    }

    /// 上限到達: キープ8匹・上限9匹の釣行で +1 を1回押し、W5 アラートを見せる。
    func testVideo02LimitAlert() {
        let app = launch(mode: "watchLimit")

        guard plusOneButton(app, total: 8).waitForExistence(timeout: 30) else { return }
        pause(3)
        tapPlusOne(app, from: 8, hold: 1)

        // W5（上限アラート）を見せる。
        let dismiss = app.buttons["カウントをつづける"]
        if dismiss.waitForExistence(timeout: 10) {
            pause(5)
            dismiss.tap()
            pause(2)
        }
    }

    /// 夜間モード: 夜間パレットの W2 を見せ、+1 を1回押す。
    func testVideo03NightMode() {
        let app = launch(mode: "watchActiveNight")

        guard plusOneButton(app, total: 8).waitForExistence(timeout: 30) else { return }
        pause(4)
        tapPlusOne(app, from: 8, hold: 3)
    }
}

import XCTest

/// Watch アプリの画面確認＋基本フロー用 UI テスト（screenshots ワークフロー専用）。
///
/// 起動引数 `-UITestSeed <mode>` で状態を作り分ける:
/// - `watchStart`: 魚種だけ投入・設定未受信（上限行なしの W1／基本フローの出発点）
/// - `watchStartLimit`: 上限設定 ON 相当（上限行ありの W1）
/// - `watchStartMax`: フィールド候補あり＋上限設定 ON 相当（W1 の要素が最大）
/// - `watchActive`: 進行中の釣行を投入（W2 に合計8匹で直接入る）
/// - `watchActiveNight`: 進行中の釣行＋夜間モード ON
///
/// 基本フロー（開始→+1→魚種切替→終了）は test03 で通しで確認する。
final class FishCounterWatchWatchUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            // 日本語字形で描画させるため、アプリの言語・ロケールを
            // 日本語に固定する（iOS 側の撮影と条件を揃える）。
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
            "-UITestSeed", mode,
        ]
        app.launch()
        return app
    }

    private func takeScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// W2 の +1 ボタン（ラベルに「合計 N 匹」を含む全面ボタン）。
    private func plusOneButton(_ app: XCUIApplication, total: Int) -> XCUIElement {
        app.buttons.containing(
            NSPredicate(format: "label CONTAINS %@", "合計 \(total) 匹")
        ).firstMatch
    }

    /// W3 の魚種行を選ぶ。watchOS のカルーセルリストでは、表示直後のタップや
    /// フォーカス移動で action が発火しないことがあるため、リストの落ち着きを
    /// 待ってから、W2 への遷移を確認しつつ最大3回までタップを試す。
    private func tapSpeciesRow(_ app: XCUIApplication, name: String) {
        let button = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH %@", name)
        ).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "\(name) の行が見つかりません")
        Thread.sleep(forTimeInterval: 1.5)
        for _ in 0..<3 {
            button.tap()
            if plusOneButton(app, total: 3).waitForExistence(timeout: 2) {
                return
            }
        }
    }

    func test01W1StartScreenshot() {
        let app = launch(mode: "watchStart")
        XCTAssertTrue(
            app.buttons["釣行スタート"].waitForExistence(timeout: 20),
            "W1 の開始ボタンが表示されませんでした"
        )
        XCTAssertFalse(app.staticTexts["keep-limit-label"].exists, "初期状態の W1 に上限行が出ています")
        // 夜間切替ボタンが魚種ボタンと重ならず、タップで実際に状態が
        // 変わること（実機フィードバック項目16の回帰確認）。
        let nightToggle = app.buttons["night-mode-toggle"]
        XCTAssertTrue(nightToggle.waitForExistence(timeout: 10), "夜間切替ボタンが表示されませんでした")
        XCTAssertTrue(nightToggle.isHittable, "夜間切替ボタンがタップ可能ではありません")
        let speciesButton = app.buttons["start-species-button"]
        XCTAssertTrue(speciesButton.waitForExistence(timeout: 10), "魚種ボタンが表示されませんでした")
        XCTAssertFalse(
            nightToggle.frame.intersects(speciesButton.frame),
            "夜間切替ボタンと魚種ボタンが重なっています"
        )
        takeScreenshot(app, name: "watch-01-w1-start")
        nightToggle.tap()
        XCTAssertTrue(
            app.buttons["night-mode-toggle"].label.contains("固定中"),
            "夜間切替ボタンをタップしても状態が変わりませんでした"
        )
        // 上書きは端末に残り、同じシミュレータで続く後続テストの撮影が
        // 夜間パレットに染まってしまうため、サイクルを最後まで回して
        // 「設定どおり」に戻しておく。
        nightToggle.tap()
        nightToggle.tap()
        XCTAssertTrue(
            app.buttons["night-mode-toggle"].label.contains("設定どおり"),
            "夜間切替を「設定どおり」に戻せませんでした"
        )
    }

    func test02W2CounterScreenshot() {
        let app = launch(mode: "watchActive")
        XCTAssertTrue(
            plusOneButton(app, total: 8).waitForExistence(timeout: 20),
            "W2（合計8匹）が表示されませんでした"
        )
        XCTAssertFalse(app.staticTexts["上限OFF"].exists, "上限なし釣行の W2 に上限OFFが出ています")
        XCTAssertTrue(app.buttons["リリース"].exists, "上限なし釣行の W2 にもリリース（常時表示）が出ていません")
        takeScreenshot(app, name: "watch-02-w2-counter")
    }

    /// 基本フロー: 釣行開始 → +1 を3回 → 魚種切替（W3）→ +1 → 終了（W4）→ 確定。
    func test03BasicFlow() {
        let app = launch(mode: "watchStart")
        let startButton = app.buttons["釣行スタート"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 20))
        startButton.tap()

        // W2 に入り、+1 を3回（サワラ 3匹 / 合計 3匹になる）。
        let plus0 = plusOneButton(app, total: 0)
        XCTAssertTrue(plus0.waitForExistence(timeout: 15), "W2 に遷移しませんでした")
        plus0.tap()
        XCTAssertTrue(plusOneButton(app, total: 1).waitForExistence(timeout: 10))
        plusOneButton(app, total: 1).tap()
        XCTAssertTrue(plusOneButton(app, total: 2).waitForExistence(timeout: 10))
        plusOneButton(app, total: 2).tap()
        XCTAssertTrue(plusOneButton(app, total: 3).waitForExistence(timeout: 10))

        // 魚種切替（W3）を開いて撮影し、アジへ切り替える。
        app.buttons["魚種"].tap()
        XCTAssertTrue(
            app.staticTexts["魚種を切替"].waitForExistence(timeout: 15),
            "W3（魚種リスト）が表示されませんでした"
        )
        takeScreenshot(app, name: "watch-03-w3-species-list")
        tapSpeciesRow(app, name: "アジ")

        // W2 に戻り、アジで +1（合計4匹）。
        // 画面遷移直後はタップが取りこぼされることがあるため、増えなければ再タップする。
        XCTAssertTrue(plusOneButton(app, total: 3).waitForExistence(timeout: 15))
        plusOneButton(app, total: 3).tap()
        if !plusOneButton(app, total: 4).waitForExistence(timeout: 3) {
            plusOneButton(app, total: 3).tap()
        }
        XCTAssertTrue(plusOneButton(app, total: 4).waitForExistence(timeout: 10))

        // 終了確認（W4）を開いて撮影し、確定 → サマリー（W4B）→「完了」で W1 に戻る。
        app.buttons["終了"].tap()
        let confirm = app.buttons["確定して終了"]
        if !confirm.waitForExistence(timeout: 3) {
            app.buttons["終了"].tap()
        }
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "W4 が表示されませんでした")
        takeScreenshot(app, name: "watch-04-w4-finish")
        confirm.tap()
        let done = app.buttons["完了"]
        XCTAssertTrue(done.waitForExistence(timeout: 15), "終了サマリー（W4B）が表示されませんでした")
        done.tap()
        XCTAssertTrue(
            app.buttons["釣行スタート"].waitForExistence(timeout: 15),
            "終了後に W1 へ戻りませんでした"
        )
    }

    func test04W2NightScreenshot() {
        let app = launch(mode: "watchActiveNight")
        XCTAssertTrue(
            plusOneButton(app, total: 8).waitForExistence(timeout: 20),
            "W2（夜間・合計8匹）が表示されませんでした"
        )
        takeScreenshot(app, name: "watch-05-w2-night")
    }

    /// W4（終了確認）と W4B（終了直後のサマリー）の撮影、完了→W1 復帰の確認。
    /// 基本フロー（test03）とは別経路で W4/W4B を押さえるためのテスト。
    /// 終了ボタンは W2 の通常ボタンで、リスト行タップの影響を受けない。
    func test05W4FinishScreenshot() {
        let app = launch(mode: "watchActive")
        XCTAssertTrue(
            plusOneButton(app, total: 8).waitForExistence(timeout: 20),
            "W2（合計8匹）が表示されませんでした"
        )
        app.buttons["終了"].tap()
        let confirm = app.buttons["確定して終了"]
        if !confirm.waitForExistence(timeout: 3) {
            app.buttons["終了"].tap()
        }
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "W4 が表示されませんでした")
        takeScreenshot(app, name: "watch-04-w4-finish")
        confirm.tap()
        // 確定直後はサマリー（W4B）: 合計と魚種別内訳が主役（項目17）。
        let done = app.buttons["完了"]
        XCTAssertTrue(done.waitForExistence(timeout: 15), "終了サマリー（W4B）が表示されませんでした")
        // 内訳（サワラ5匹・アジ3匹）が行として出ていること。
        XCTAssertTrue(app.staticTexts["サワラ"].waitForExistence(timeout: 10), "サマリーにサワラの行がありません")
        XCTAssertTrue(app.staticTexts["5匹"].exists, "サマリーにサワラの匹数がありません")
        XCTAssertTrue(app.staticTexts["アジ"].exists, "サマリーにアジの行がありません")
        XCTAssertTrue(app.staticTexts["3匹"].exists, "サマリーにアジの匹数がありません")
        // 画面遷移のアニメーションが落ち着いてから撮る（遷移直後の撮影では
        // 内容が下にずれて内訳が写らないため）。
        Thread.sleep(forTimeInterval: 2)
        takeScreenshot(app, name: "watch-10-w4-summary")
        // 内訳が最初の表示範囲に収まらない場合でも、スクロールで
        // 目視確認できることを写しておく。app.swipeUp() は画面下部の
        // 「完了」ボタン（ScrollView の外）からドラッグが始まりスクロール
        // しないため、ScrollView の中から始める座標ドラッグで送る。
        let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.33))
        dragStart.press(forDuration: 0.1, thenDragTo: dragEnd)
        Thread.sleep(forTimeInterval: 1)
        takeScreenshot(app, name: "watch-11-w4-summary-scrolled")
        done.tap()
        XCTAssertTrue(
            app.buttons["釣行スタート"].waitForExistence(timeout: 15),
            "終了後に W1 へ戻りませんでした"
        )
    }

    /// 上限接近状態の W2。画面全体へ溶け込む背景と、丸い進捗バーを確認する。
    func test07W2LimitApproachingScreenshot() {
        let app = launch(mode: "watchLimit")
        XCTAssertTrue(
            plusOneButton(app, total: 8).waitForExistence(timeout: 20),
            "W2（上限接近・合計8匹）が表示されませんでした"
        )
        XCTAssertTrue(
            app.staticTexts["キープ 8/9 匹"].waitForExistence(timeout: 10),
            "上限接近状態のキープ数が表示されませんでした"
        )
        takeScreenshot(app, name: "watch-07-w2-limit-approaching")
    }

    /// W1 の最悪条件（フィールド候補あり＋上限行 ON）: 縦要素が最大でも
    /// 「釣行スタート」ボタンまで届くことの確認。小さい Watch では内容が
    /// 画面に収まらないため、必要ならスクロールしてボタンがタップ可能に
    /// なることまで見る（レイアウト溢れの回帰テスト）。
    func test08W1StartMaxScreenshot() {
        let app = launch(mode: "watchStartMax")
        let startButton = app.buttons["釣行スタート"]
        XCTAssertTrue(
            startButton.waitForExistence(timeout: 20),
            "W1（最悪条件）の開始ボタンが表示されませんでした"
        )
        XCTAssertTrue(
            app.staticTexts["keep-limit-label"].waitForExistence(timeout: 10),
            "W1（最悪条件）に上限行が表示されませんでした"
        )
        XCTAssertTrue(
            app.staticTexts["フィールド"].waitForExistence(timeout: 10),
            "W1（最悪条件）にフィールド見出しが表示されませんでした"
        )
        // 最悪条件でも夜間切替ボタンが魚種ボタンと重ならずタップ可能
        // であること（実機フィードバック項目16の回帰確認）。
        let nightToggle = app.buttons["night-mode-toggle"]
        XCTAssertTrue(nightToggle.waitForExistence(timeout: 10), "W1（最悪条件）に夜間切替ボタンが表示されませんでした")
        XCTAssertTrue(nightToggle.isHittable, "W1（最悪条件）で夜間切替ボタンがタップ可能ではありません")
        let speciesButton = app.buttons["start-species-button"]
        XCTAssertTrue(speciesButton.waitForExistence(timeout: 10), "W1（最悪条件）に魚種ボタンが表示されませんでした")
        XCTAssertFalse(
            nightToggle.frame.intersects(speciesButton.frame),
            "W1（最悪条件）で夜間切替ボタンと魚種ボタンが重なっています"
        )
        takeScreenshot(app, name: "watch-08-w1-start-max")
        // 収まっていない場合はスクロールで開始ボタンまで届くこと。
        for _ in 0..<3 where !startButton.isHittable {
            app.swipeUp()
        }
        takeScreenshot(app, name: "watch-09-w1-start-max-scrolled")
        XCTAssertTrue(
            startButton.isHittable,
            "スクロールしても開始ボタンに届きませんでした（frame: \(startButton.frame)）"
        )
    }

    /// iPhone 設定でキープ上限アラートを ON にした場合だけ出る W1 の上限行。
    func test06W1LimitEnabledScreenshot() {
        let app = launch(mode: "watchStartLimit")
        XCTAssertTrue(
            app.buttons["釣行スタート"].waitForExistence(timeout: 20),
            "W1 の開始ボタンが表示されませんでした"
        )
        XCTAssertTrue(
            app.staticTexts["keep-limit-label"].waitForExistence(timeout: 10),
            "設定 ON 相当の W1 に上限行が表示されませんでした"
        )
        takeScreenshot(app, name: "watch-06-w1-limit-enabled")
    }

    // MARK: - 魚種のその場新規作成（W1B / W3）

    /// 魚種リスト末尾の「新規作成」行までスクロールしてタップする。
    ///
    /// カルーセルリストでは画面外の行がアクセシビリティ階層に現れないため、
    /// 行は「送りながら探す」必要がある（存在確認→スワイプを繰り返す）。
    /// 見つけてタップできたら true を返す。
    private func tryTapCreateSpeciesRow(_ app: XCUIApplication) -> Bool {
        let createRow = app.buttons["新規作成"]
        for _ in 0..<12 {
            if createRow.exists && createRow.isHittable {
                createRow.tap()
                return true
            }
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.6)
        }
        if createRow.exists && createRow.isHittable {
            createRow.tap()
            return true
        }
        return false
    }

    /// 「新規作成」行から作成画面を開き、名前を入力して「作成」まで進める。
    ///
    /// 入力は watchOS 標準のテキスト入力に委ねる設計のため、フィールドを
    /// タップしてシステムの入力 UI を出し、`typeText` で流し込む。
    private func createSpeciesFromList(_ app: XCUIApplication, name: String, screenshot: String) {
        // リストの落ち着きを待つ（tapSpeciesRow と同じ作法）。
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(
            tryTapCreateSpeciesRow(app),
            "魚種リストに「新規作成」行が見つかりませんでした"
        )
        takeScreenshot(app, name: "watch-15-species-list-debug")
        let field = app.textFields["魚種名"]
        if !field.waitForExistence(timeout: 5) {
            // リスト行のタップ取りこぼし時は1回だけ再タップを試す
            // （既に作成画面へ進んでいたら行は無いので結果は無視する）。
            _ = tryTapCreateSpeciesRow(app)
        }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "作成画面の入力欄が表示されませんでした")
        takeScreenshot(app, name: screenshot)
        // 作成画面の表示直後は入力 UI の提示準備ができていないことがあるため、
        // 画面の落ち着きを待ってからフィールドをタップする
        // （tapSpeciesRow の 1.5s 待ちと同じ作法。初回実装ではこの待ちがなく、
        // タップしても入力 UI が提示されず typeText が
        // "no keyboard focus" で失敗した）。
        Thread.sleep(forTimeInterval: 2)
        field.tap()
        // 入力 UI（シート）の提示を待つ。
        Thread.sleep(forTimeInterval: 3)
        takeScreenshot(app, name: "watch-16-create-input-debug")
        // 入力 UI がシートとして提示された場合は、その側の入力欄
        // （最後に現れた TextField）へ入力する。提示されなければ
        // 元のフィールドへ入力する。
        // （XCUIElement.hasKeyboardFocus は watchOS 向け XCTest では
        // 使えないため、欄の増減で判定する。）
        let fields = app.textFields.allElementsBoundByIndex
        if fields.count > 1, let sheetField = fields.last {
            sheetField.typeText(name)
        } else {
            field.typeText(name)
        }
        let createButton = app.buttons["作成"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 10), "「作成」ボタンが表示されませんでした")
        // 入力が反映され、作成ボタンが有効になるまで待つ。
        let enabledExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: createButton)
        XCTAssertEqual(
            XCTWaiter().wait(for: [enabledExpectation], timeout: 10), .completed,
            "「作成」ボタンが有効になりませんでした（入力が反映されていない可能性）"
        )
        createButton.tap()
    }

    /// 開始前の新規作成: W1B で作った魚種がそのまま本命になり、開始後の
    /// 現在魚種にもなる。シードに無い名前（カンパチ）で実際に新規作成する
    /// （「タイ」はシード投入済みのため重複経路の確認になってしまう）。
    func test09CreateSpeciesBeforeStart() {
        let app = launch(mode: "watchStart")
        XCTAssertTrue(app.buttons["釣行スタート"].waitForExistence(timeout: 20))
        // W1 の本命ボタン（ラベルは魚種名そのもの）をタップして W1B を開く。
        let favoriteButton = app.buttons["start-species-button"]
        XCTAssertTrue(favoriteButton.waitForExistence(timeout: 10), "W1 の本命ボタンが表示されませんでした")
        favoriteButton.tap()
        XCTAssertTrue(
            app.staticTexts["本命魚種を選ぶ"].waitForExistence(timeout: 15),
            "W1B（本命選択）が表示されませんでした"
        )
        createSpeciesFromList(app, name: "カンパチ", screenshot: "watch-13-w1b-create-species")
        // W1 に戻り、本命がカンパチになっている。
        XCTAssertTrue(favoriteButton.waitForExistence(timeout: 15), "作成後に W1 へ戻りませんでした")
        XCTAssertTrue(
            favoriteButton.label.contains("カンパチ"),
            "本命がカンパチになっていません: \(favoriteButton.label)"
        )
        // 釣行スタート → W2 の現在魚種がカンパチ。
        app.buttons["釣行スタート"].tap()
        XCTAssertTrue(plusOneButton(app, total: 0).waitForExistence(timeout: 15), "W2 に遷移しませんでした")
        XCTAssertTrue(
            app.staticTexts["カンパチ"].waitForExistence(timeout: 10),
            "W2 の現在魚種がカンパチではありません"
        )
    }

    /// 釣行中の新規作成: W3 で作った魚種へそのまま切り替わり、続けて数えられる。
    func test10CreateSpeciesDuringTrip() {
        let app = launch(mode: "watchStart")
        let startButton = app.buttons["釣行スタート"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 20))
        startButton.tap()
        XCTAssertTrue(plusOneButton(app, total: 0).waitForExistence(timeout: 15), "W2 に遷移しませんでした")
        plusOneButton(app, total: 0).tap()
        XCTAssertTrue(plusOneButton(app, total: 1).waitForExistence(timeout: 10))
        // W3 を開いて新規作成する。
        app.buttons["魚種"].tap()
        XCTAssertTrue(
            app.staticTexts["魚種を切替"].waitForExistence(timeout: 15),
            "W3（魚種リスト）が表示されませんでした"
        )
        createSpeciesFromList(app, name: "ヒラメ", screenshot: "watch-12-w3-create-species")
        // W2 に戻り、現在魚種がヒラメになっている。
        XCTAssertTrue(plusOneButton(app, total: 1).waitForExistence(timeout: 15), "作成後に W2 へ戻りませんでした")
        XCTAssertTrue(
            app.staticTexts["ヒラメ"].waitForExistence(timeout: 10),
            "W2 の現在魚種がヒラメではありません"
        )
        // ヒラメで +1 → 合計2匹になる。
        plusOneButton(app, total: 1).tap()
        XCTAssertTrue(
            plusOneButton(app, total: 2).waitForExistence(timeout: 10),
            "ヒラメで +1 しても合計2匹になりませんでした"
        )
    }

    /// 既存魚種名での作成: 重複作成されず、既存の魚種がそのまま選ばれる。
    func test11CreateExistingSpeciesSelectsIt() {
        let app = launch(mode: "watchStart")
        let startButton = app.buttons["釣行スタート"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 20))
        startButton.tap()
        XCTAssertTrue(plusOneButton(app, total: 0).waitForExistence(timeout: 15), "W2 に遷移しませんでした")
        app.buttons["魚種"].tap()
        XCTAssertTrue(
            app.staticTexts["魚種を切替"].waitForExistence(timeout: 15),
            "W3（魚種リスト）が表示されませんでした"
        )
        createSpeciesFromList(app, name: "アジ", screenshot: "watch-14-w3-create-existing")
        // 既存のアジが選ばれて W2 に戻る。
        XCTAssertTrue(plusOneButton(app, total: 0).waitForExistence(timeout: 15), "作成後に W2 へ戻りませんでした")
        XCTAssertTrue(
            app.staticTexts["アジ"].waitForExistence(timeout: 10),
            "W2 の現在魚種がアジではありません"
        )
        // W3 を再度開き、アジの行が1つだけであることを確認する（重複作成なし）。
        app.buttons["魚種"].tap()
        XCTAssertTrue(
            app.staticTexts["魚種を切替"].waitForExistence(timeout: 15),
            "W3 が再表示されませんでした"
        )
        let ajiRows = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH %@", "アジ")
        )
        XCTAssertEqual(ajiRows.count, 1, "アジの行が重複しています")
    }
}

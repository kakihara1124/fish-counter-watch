import XCTest
@testable import FishingCore

/// タイドグラフ拡大表示のズーム計算（`TideChartZoom`）のテスト。
///
/// 範囲は 2026-12-13 0:00（JST）から24時間を基準にし、初期表示幅は
/// 拡大表示の既定（12時間）を使う。
final class TideChartZoomTests: XCTestCase {

    private let rangeStart = Date(timeIntervalSince1970: 1_797_087_600) // 2026-12-13 00:00 JST
    private let rangeLength: TimeInterval = 24 * 3600

    private func at(hours: Double) -> Date {
        rangeStart.addingTimeInterval(hours * 3600)
    }

    // MARK: - 初期ウィンドウ

    func testInitialWindowIsAnchoredToRangeEnd() {
        let window = TideChartZoom.initialWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            initialLength: 12 * 3600)
        XCTAssertEqual(window.length, 12 * 3600)
        XCTAssertEqual(window.start, at(hours: 12))
        XCTAssertEqual(window.end, at(hours: 24))
    }

    func testInitialWindowClampsLengthToRange() {
        // 範囲より長い初期幅を指定しても全体表示になる。
        let window = TideChartZoom.initialWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            initialLength: 48 * 3600)
        XCTAssertEqual(window.length, rangeLength)
        XCTAssertEqual(window.start, rangeStart)
    }

    // MARK: - ピンチ

    func testZoomInAroundCenterHalvesLengthAndKeepsCenter() {
        let base = TideChartZoom.Window(start: at(hours: 12), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 2, anchor: base.center)
        XCTAssertEqual(window.length, 6 * 3600)
        XCTAssertEqual(window.center, base.center)
    }

    func testZoomOutDoublesLength() {
        let base = TideChartZoom.Window(start: at(hours: 15), length: 6 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.5, anchor: base.center)
        XCTAssertEqual(window.length, 12 * 3600)
        XCTAssertEqual(window.center, base.center)
    }

    func testZoomKeepsAnchorFraction() {
        // アンカーがウィンドウの 1/4 の位置にある場合、拡大後も 1/4 に残る。
        let base = TideChartZoom.Window(start: at(hours: 0), length: 12 * 3600)
        let anchor = at(hours: 3)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 2, anchor: anchor)
        XCTAssertEqual(window.length, 6 * 3600)
        XCTAssertEqual(
            anchor.timeIntervalSince(window.start) / window.length,
            0.25, accuracy: 0.0001)
    }

    func testZoomOutBeyondFullRangeClampsToFullRange() {
        let base = TideChartZoom.Window(start: at(hours: 6), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.1, anchor: base.center)
        XCTAssertEqual(window.length, rangeLength)
        XCTAssertEqual(window.start, rangeStart)
        XCTAssertEqual(window.end, at(hours: 24))
    }

    func testZoomInBeyondMinimumClampsToMinimumLength() {
        let base = TideChartZoom.Window(start: at(hours: 12), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 100, anchor: base.center)
        XCTAssertEqual(window.length, TideChartZoom.minimumVisibleLength)
        XCTAssertEqual(window.center, base.center)
    }

    func testZoomNearRangeEndClampsStart() {
        // 末尾近くを中心に縮小すると、末尾が範囲に収まるよう開始が引っ張られる。
        let base = TideChartZoom.Window(start: at(hours: 20), length: 2 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.25, anchor: at(hours: 21))
        XCTAssertEqual(window.length, 8 * 3600)
        XCTAssertEqual(window.end, at(hours: 24))
    }

    func testZoomNearRangeStartClampsStart() {
        let base = TideChartZoom.Window(start: at(hours: 0), length: 2 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.25, anchor: at(hours: 1))
        XCTAssertEqual(window.length, 8 * 3600)
        XCTAssertEqual(window.start, rangeStart)
    }

    func testZoomWithMagnificationOneKeepsWindow() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 1, anchor: base.center)
        XCTAssertEqual(window, base)
    }

    func testZoomWithInvalidMagnificationKeepsClampedBase() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0, anchor: base.center)
        XCTAssertEqual(window, base)
    }

    // MARK: - クランプ

    func testClampedLengthForRangeShorterThanMinimum() {
        // 範囲自体が下限より短い場合は全体しかあり得ない。
        XCTAssertEqual(
            TideChartZoom.clampedLength(1800, rangeLength: 1800), 1800)
        XCTAssertEqual(
            TideChartZoom.clampedLength(7200, rangeLength: 1800), 1800)
    }

    func testClampedLengthForEmptyRange() {
        XCTAssertEqual(TideChartZoom.clampedLength(3600, rangeLength: 0), 0)
        XCTAssertEqual(TideChartZoom.clampedLength(3600, rangeLength: -60), 0)
    }

    func testInitialWindowClampsLengthToMinimum() {
        // 初期幅が下限未満なら下限（1時間）に丸められ、末尾寄せは維持される。
        let window = TideChartZoom.initialWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            initialLength: 1800)
        XCTAssertEqual(window.length, TideChartZoom.minimumVisibleLength)
        XCTAssertEqual(window.end, at(hours: 24))
    }

    // MARK: - アンカーがウィンドウ外（fraction のクランプ）

    func testZoomWithAnchorBeforeWindowClampsFractionToZero() {
        let base = TideChartZoom.Window(start: at(hours: 12), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 2, anchor: at(hours: 0))
        XCTAssertEqual(window.length, 6 * 3600)
        // fraction が 0 に丸められるため、ウィンドウ開始はアンカーに一致する。
        XCTAssertEqual(window.start, at(hours: 0))
    }

    func testZoomWithAnchorAfterWindowClampsFractionToOne() {
        let base = TideChartZoom.Window(start: at(hours: 0), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 2, anchor: at(hours: 24))
        XCTAssertEqual(window.length, 6 * 3600)
        XCTAssertEqual(window.end, at(hours: 24))
    }

    // MARK: - 異常な倍率

    func testZoomWithNegativeMagnificationKeepsClampedBase() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: -2, anchor: base.center)
        XCTAssertEqual(window, base)
    }

    func testZoomWithNaNMagnificationKeepsClampedBase() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: .nan, anchor: base.center)
        XCTAssertEqual(window, base)
    }

    // MARK: - 連続ピンチの合成

    func testSequentialZoomsComposeAroundCenter() {
        // 1回目の結果を次の基準にして2倍を2回かけると、中心を保ったまま
        // 1回の4倍と同じ結果になる（ジェスチャ開始時点基準の性質の担保）。
        let base = TideChartZoom.Window(start: at(hours: 6), length: 16 * 3600)
        let once = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 2, anchor: base.center)
        let twice = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: once, magnification: 2, anchor: once.center)
        let single = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 4, anchor: base.center)
        XCTAssertEqual(twice, single)
        XCTAssertEqual(twice.length, 4 * 3600)
    }

    // MARK: - パン（項目35）

    func testPanRightDragMovesWindowEarlier() {
        // 指を右へプロット幅の半分ドラッグ → 表示幅の半分だけ早い時刻へ。
        let base = TideChartZoom.Window(start: at(hours: 12), length: 12 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: 150, plotWidth: 300)
        XCTAssertEqual(window.start, at(hours: 6))
        XCTAssertEqual(window.length, base.length)
    }

    func testPanLeftDragMovesWindowLater() {
        let base = TideChartZoom.Window(start: at(hours: 0), length: 12 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: -150, plotWidth: 300)
        XCTAssertEqual(window.start, at(hours: 6))
        XCTAssertEqual(window.length, base.length)
    }

    func testPanClampsAtRangeStart() {
        // 先頭より前へは行かない。
        let base = TideChartZoom.Window(start: at(hours: 2), length: 12 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: 300, plotWidth: 300)
        XCTAssertEqual(window.start, rangeStart)
        XCTAssertEqual(window.end, at(hours: 12))
    }

    func testPanClampsAtRangeEnd() {
        // 末尾より後へは行かない。
        let base = TideChartZoom.Window(start: at(hours: 10), length: 12 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: -300, plotWidth: 300)
        XCTAssertEqual(window.start, at(hours: 12))
        XCTAssertEqual(window.end, at(hours: 24))
    }

    func testPanWithZeroPlotWidthKeepsWindow() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: 100, plotWidth: 0)
        XCTAssertEqual(window, base)
    }

    func testPanWithNegativePlotWidthKeepsWindow() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: 100, plotWidth: -300)
        XCTAssertEqual(window, base)
    }

    func testPanWithZeroTranslationKeepsWindow() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: 0, plotWidth: 300)
        XCTAssertEqual(window, base)
    }

    // MARK: - パンの異常入力（項目35レビュー小-3）

    func testPanWithNaNTranslationKeepsWindow() {
        // NaN がウィンドウ状態へ伝播して表示が壊れないこと。
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: .nan, plotWidth: 300)
        XCTAssertEqual(window, base)
    }

    func testPanWithInfiniteTranslationKeepsWindow() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        for translation in [Double.infinity, -Double.infinity] {
            let window = TideChartZoom.pannedWindow(
                rangeStart: rangeStart, rangeLength: rangeLength,
                base: base, translationX: translation, plotWidth: 300)
            XCTAssertEqual(window, base)
        }
    }

    func testPanWithNaNPlotWidthKeepsWindow() {
        // NaN > 0 が false のためガード側に倒れ、基準ウィンドウを返す。
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: 100, plotWidth: .nan)
        XCTAssertEqual(window, base)
    }

    // MARK: - パンの差分積み上げの合成（項目35レビュー小-3）

    func testPanSplitDeltasComposeToSingleApplication() {
        // View 側の使い方（イベント毎に差分を現在のウィンドウへ積み上げ）
        // が、一括適用と一致すること。
        let base = TideChartZoom.Window(start: at(hours: 6), length: 12 * 3600)
        var accumulated = base
        for delta in [-50.0, -50, -50] {
            accumulated = TideChartZoom.pannedWindow(
                rangeStart: rangeStart, rangeLength: rangeLength,
                base: accumulated, translationX: delta, plotWidth: 300)
        }
        let single = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: -150, plotWidth: 300)
        XCTAssertEqual(accumulated, single)
        XCTAssertEqual(accumulated.start, at(hours: 12))
    }

    func testPanReverseAfterEndClampFollowsImmediately() {
        // 末尾でクランプされた後に逆方向へ戻すと、デッドゾーンなく
        // 即座に追従すること（差分方式を選んだ利点の担保）。
        let base = TideChartZoom.Window(start: at(hours: 10), length: 12 * 3600)
        let clamped = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, translationX: -300, plotWidth: 300)
        XCTAssertEqual(clamped.start, at(hours: 12))
        let reversed = TideChartZoom.pannedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: clamped, translationX: 150, plotWidth: 300)
        XCTAssertEqual(reversed.start, at(hours: 6))
        XCTAssertEqual(reversed.length, base.length)
    }

    // MARK: - パン差分 panDelta（項目35レビュー中-1）

    func testPanDeltaWithoutLastTranslationIsZero() {
        // ジェスチャ初回イベントは基準取り直しとして差分 0。
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: 10, lastTranslationX: nil), 0)
    }

    func testPanDeltaReturnsDifference() {
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: 130, lastTranslationX: 100),
            30)
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: 70, lastTranslationX: 100),
            -30)
    }

    func testPanDeltaAtThresholdIsKept() {
        XCTAssertEqual(
            TideChartZoom.panDelta(
                translationX: 200,
                lastTranslationX: 200 - TideChartZoom.maximumPanDeltaPerEvent),
            TideChartZoom.maximumPanDeltaPerEvent)
    }

    func testPanDeltaWithDiscontinuityIsZero() {
        // キャンセルで前回の最終 translation（300）が残り、新規ドラッグの
        // 初回 translation（約10）と不連続になった場合は差分を捨てる。
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: 10, lastTranslationX: 300), 0)
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: -10, lastTranslationX: -300),
            0)
    }

    func testPanDeltaWithNonFiniteInputIsZero() {
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: .nan, lastTranslationX: 100),
            0)
        XCTAssertEqual(
            TideChartZoom.panDelta(
                translationX: .infinity, lastTranslationX: 100), 0)
        XCTAssertEqual(
            TideChartZoom.panDelta(translationX: 10, lastTranslationX: .nan),
            0)
        XCTAssertEqual(
            TideChartZoom.panDelta(
                translationX: 10, lastTranslationX: .infinity), 0)
    }

    // MARK: - 目盛り刻み

    func testAxisStrideBoundaries() {
        XCTAssertEqual(
            TideChartZoom.axisStride(visibleLength: 24 * 3600),
            .init(unit: .hour, count: 6))
        XCTAssertEqual(
            TideChartZoom.axisStride(visibleLength: 12 * 3600),
            .init(unit: .hour, count: 3))
        XCTAssertEqual(
            TideChartZoom.axisStride(visibleLength: 6 * 3600),
            .init(unit: .hour, count: 1))
        XCTAssertEqual(
            TideChartZoom.axisStride(visibleLength: 2 * 3600),
            .init(unit: .minute, count: 30))
        XCTAssertEqual(
            TideChartZoom.axisStride(visibleLength: 3600),
            .init(unit: .minute, count: 15))
    }
}

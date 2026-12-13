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

    func testPinchInAroundCenterHalvesLengthAndKeepsCenter() {
        let base = TideChartZoom.Window(start: at(hours: 12), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 2, anchor: base.center)
        XCTAssertEqual(window.length, 6 * 3600)
        XCTAssertEqual(window.center, base.center)
    }

    func testPinchOutDoublesLength() {
        let base = TideChartZoom.Window(start: at(hours: 15), length: 6 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.5, anchor: base.center)
        XCTAssertEqual(window.length, 12 * 3600)
        XCTAssertEqual(window.center, base.center)
    }

    func testPinchKeepsAnchorFraction() {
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

    func testPinchOutBeyondFullRangeClampsToFullRange() {
        let base = TideChartZoom.Window(start: at(hours: 6), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.1, anchor: base.center)
        XCTAssertEqual(window.length, rangeLength)
        XCTAssertEqual(window.start, rangeStart)
        XCTAssertEqual(window.end, at(hours: 24))
    }

    func testPinchInBeyondMinimumClampsToMinimumLength() {
        let base = TideChartZoom.Window(start: at(hours: 12), length: 12 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 100, anchor: base.center)
        XCTAssertEqual(window.length, TideChartZoom.minimumVisibleLength)
        XCTAssertEqual(window.center, base.center)
    }

    func testPinchNearRangeEndClampsStart() {
        // 末尾近くを中心に縮小すると、末尾が範囲に収まるよう開始が引っ張られる。
        let base = TideChartZoom.Window(start: at(hours: 20), length: 2 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.25, anchor: at(hours: 21))
        XCTAssertEqual(window.length, 8 * 3600)
        XCTAssertEqual(window.end, at(hours: 24))
    }

    func testPinchNearRangeStartClampsStart() {
        let base = TideChartZoom.Window(start: at(hours: 0), length: 2 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 0.25, anchor: at(hours: 1))
        XCTAssertEqual(window.length, 8 * 3600)
        XCTAssertEqual(window.start, rangeStart)
    }

    func testPinchWithMagnificationOneKeepsWindow() {
        let base = TideChartZoom.Window(start: at(hours: 8), length: 8 * 3600)
        let window = TideChartZoom.pinchedWindow(
            rangeStart: rangeStart, rangeLength: rangeLength,
            base: base, magnification: 1, anchor: base.center)
        XCTAssertEqual(window, base)
    }

    func testPinchWithInvalidMagnificationKeepsClampedBase() {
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
}

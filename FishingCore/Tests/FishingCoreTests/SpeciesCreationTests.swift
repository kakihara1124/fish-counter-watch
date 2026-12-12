import XCTest
@testable import FishingCore

/// Watch の魚種その場作成後の分岐（`SpeciesCreationDecision`）を固定する。
/// 画面遷移の実処理は WatchSessionModel 側にあるため、ここでは
/// 「遷移元 × プランロック」から決まる分岐の決定だけを検証する。
final class SpeciesCreationDecisionTests: XCTestCase {

    func testStartSelectionSelectsCreatedSpecies() {
        XCTAssertEqual(
            SpeciesCreationDecision.outcome(origin: .startSelection, isPlanLocked: false),
            .selectCreatedSpecies
        )
    }

    func testStartSelectionSelectsCreatedSpeciesEvenWhenLocked() {
        // 開始前はロックの概念が無いため、ロック有無に依らず選択して進む。
        XCTAssertEqual(
            SpeciesCreationDecision.outcome(origin: .startSelection, isPlanLocked: true),
            .selectCreatedSpecies
        )
    }

    func testSwitchingSelectsCreatedSpeciesWhenNotLocked() {
        XCTAssertEqual(
            SpeciesCreationDecision.outcome(origin: .switching, isPlanLocked: false),
            .selectCreatedSpecies
        )
    }

    func testSwitchingReturnsToListOnlyWhenLocked() {
        // フリー釣行中で本命以外の魚種はロックされ選べないため、
        // 作成のみ行い一覧へ戻す（魚種はロック行として一覧に出る）。
        XCTAssertEqual(
            SpeciesCreationDecision.outcome(origin: .switching, isPlanLocked: true),
            .returnToListOnly
        )
    }
}

import XCTest
@testable import FishingCore

final class UndoTests: XCTestCase {

    private let tripID = UUID()
    private let sawara = UUID()
    private let tai = UUID()

    func testTargetIsLatestValidHit() {
        let hits = [
            makeHit(tripID: tripID, speciesID: sawara, at: 100),
            makeHit(tripID: tripID, speciesID: sawara, at: 300),
            makeHit(tripID: tripID, speciesID: sawara, at: 200)
        ]
        XCTAssertEqual(Undo.target(in: hits)?.caughtAt, Date(timeIntervalSince1970: 300))
    }

    func testTargetIgnoresDeletedHits() {
        let hits = [
            makeHit(tripID: tripID, speciesID: sawara, at: 100),
            makeHit(tripID: tripID, speciesID: sawara, at: 300, deleted: true)
        ]
        XCTAssertEqual(Undo.target(in: hits)?.caughtAt, Date(timeIntervalSince1970: 100))
    }

    func testTargetAfterSpeciesSwitchIsLastHitOverall() {
        // サワラ→タイに切り替えた直後の Undo は、タイ（最後のヒット）が対象。
        // 逆にタイを数える前にサワラへ戻して押した場合はサワラの最後が対象になる。
        let hits = [
            makeHit(tripID: tripID, speciesID: sawara, at: 100),
            makeHit(tripID: tripID, speciesID: tai, at: 200)
        ]
        XCTAssertEqual(Undo.target(in: hits)?.speciesID, tai)
    }

    func testTargetIsNilWhenNoValidHits() {
        XCTAssertNil(Undo.target(in: []))
        XCTAssertNil(Undo.target(in: [makeHit(tripID: tripID, speciesID: sawara, at: 100, deleted: true)]))
    }
}

final class SizeConversionTests: XCTestCase {

    func testCmToInchRoundsToTenth() {
        // プロトタイプ準拠: 62cm → 24.4in / 104cm → 40.9in
        XCTAssertEqual(SizeConversion.displayValue(fromCm: 62, unit: .inch), 24.4, accuracy: 0.0001)
        XCTAssertEqual(SizeConversion.displayValue(fromCm: 104, unit: .inch), 40.9, accuracy: 0.0001)
    }

    func testInchInputBackToCm() {
        // プロトタイプ準拠: 10in → 25.4cm
        XCTAssertEqual(SizeConversion.cmValue(fromDisplay: 10, unit: .inch), 25.4, accuracy: 0.0001)
    }

    func testCmPassesThrough() {
        XCTAssertEqual(SizeConversion.displayValue(fromCm: 62.5, unit: .centimeter), 62.5, accuracy: 0.0001)
        XCTAssertEqual(SizeConversion.cmValue(fromDisplay: 62.5, unit: .centimeter), 62.5, accuracy: 0.0001)
    }

    func testFormatted() {
        XCTAssertEqual(SizeConversion.formatted(cm: 62, unit: .centimeter), "62cm")
        XCTAssertEqual(SizeConversion.formatted(cm: 62, unit: .inch), "24.4in")
    }
}

final class MilestoneTests: XCTestCase {

    func testMilestoneIsPerSpeciesEvery10() {
        XCTAssertFalse(Milestone.isMilestone(speciesCount: 0))
        XCTAssertFalse(Milestone.isMilestone(speciesCount: 9))
        XCTAssertTrue(Milestone.isMilestone(speciesCount: 10))
        XCTAssertFalse(Milestone.isMilestone(speciesCount: 11))
        XCTAssertTrue(Milestone.isMilestone(speciesCount: 20))
    }

    func testRemainingToNext() {
        XCTAssertEqual(Milestone.remainingToNext(speciesCount: 0), 10)
        XCTAssertEqual(Milestone.remainingToNext(speciesCount: 7), 3)
        XCTAssertEqual(Milestone.remainingToNext(speciesCount: 10), 10)
    }
}

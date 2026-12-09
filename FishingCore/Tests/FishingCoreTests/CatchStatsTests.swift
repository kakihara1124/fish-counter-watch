import XCTest
@testable import FishingCore

final class CatchStatsTests: XCTestCase {

    private let tripID = UUID()
    private let sawara = UUID()
    private let tai = UUID()

    func testTotalCountIncludesReleasedButExcludesDeleted() {
        let hits = [
            makeHit(tripID: tripID, speciesID: sawara, at: 100),
            makeHit(tripID: tripID, speciesID: sawara, at: 200, kept: false), // リリースも総数に数える
            makeHit(tripID: tripID, speciesID: tai, at: 300),
            makeHit(tripID: tripID, speciesID: tai, at: 400, deleted: true)   // 論理削除は数えない
        ]
        XCTAssertEqual(CatchStats.totalCount(hits), 3)
    }

    func testCountBySpeciesStartsAtZeroPerSpecies() {
        // サワラ3匹のあとタイに切り替えたら、タイは0から（数は保持される）
        let hits = (0..<3).map { makeHit(tripID: tripID, speciesID: sawara, at: TimeInterval($0 * 100)) }
        XCTAssertEqual(CatchStats.count(hits, forSpecies: sawara), 3)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: tai), 0)

        let withTai = hits + [makeHit(tripID: tripID, speciesID: tai, at: 1000)]
        XCTAssertEqual(CatchStats.count(withTai, forSpecies: tai), 1)
        XCTAssertEqual(CatchStats.count(withTai, forSpecies: sawara), 3) // 前魚種の数は保持
    }

    func testKeptCountExcludesReleased() {
        let hits = [
            makeHit(tripID: tripID, speciesID: sawara, at: 100),
            makeHit(tripID: tripID, speciesID: sawara, at: 200, kept: false),
            makeHit(tripID: tripID, speciesID: sawara, at: 300, kept: false),
            makeHit(tripID: tripID, speciesID: tai, at: 400)
        ]
        XCTAssertEqual(CatchStats.keptCount(hits), 2)
        XCTAssertEqual(CatchStats.keptCount(hits, forSpecies: sawara), 1)
        XCTAssertEqual(CatchStats.releasedCount(hits), 2)
    }

    func testEmptyHits() {
        XCTAssertEqual(CatchStats.totalCount([]), 0)
        XCTAssertEqual(CatchStats.keptCount([]), 0)
        XCTAssertTrue(CatchStats.countBySpecies([]).isEmpty)
    }
}

final class KeepLimitTests: XCTestCase {

    func testNoLimit() {
        XCTAssertEqual(KeepLimit.status(keptCount: 100, limit: nil), .noLimit)
        XCTAssertNil(KeepLimit.remaining(keptCount: 3, limit: nil))
    }

    func testBoundariesWithLimit10() {
        XCTAssertEqual(KeepLimit.status(keptCount: 0, limit: 10), .under)
        XCTAssertEqual(KeepLimit.status(keptCount: 7, limit: 10), .under)
        XCTAssertEqual(KeepLimit.status(keptCount: 8, limit: 10), .approaching) // 80%
        XCTAssertEqual(KeepLimit.status(keptCount: 9, limit: 10), .approaching)
        XCTAssertEqual(KeepLimit.status(keptCount: 10, limit: 10), .reached)
        XCTAssertEqual(KeepLimit.status(keptCount: 11, limit: 10), .reached)
        XCTAssertEqual(KeepLimit.remaining(keptCount: 10, limit: 10), 0)
        XCTAssertEqual(KeepLimit.remaining(keptCount: 4, limit: 10), 6)
    }

    func testSmallLimits() {
        // 上限1: 「接近」域は存在せず、未満 → 到達に直行する（割合ベース規則の帰結。
        // レビュー 1-6 の仕様確認として現行規則を固定する）
        XCTAssertEqual(KeepLimit.status(keptCount: 0, limit: 1), .under)
        XCTAssertEqual(KeepLimit.status(keptCount: 1, limit: 1), .reached)
        XCTAssertEqual(KeepLimit.remaining(keptCount: 0, limit: 1), 1)

        // 上限2: キープ1は 80%（1.6）に届かないため未満
        XCTAssertEqual(KeepLimit.status(keptCount: 0, limit: 2), .under)
        XCTAssertEqual(KeepLimit.status(keptCount: 1, limit: 2), .under)
        XCTAssertEqual(KeepLimit.status(keptCount: 2, limit: 2), .reached)

        // 上限5: キープ4（=80%）から接近
        XCTAssertEqual(KeepLimit.status(keptCount: 3, limit: 5), .under)
        XCTAssertEqual(KeepLimit.status(keptCount: 4, limit: 5), .approaching)
        XCTAssertEqual(KeepLimit.status(keptCount: 5, limit: 5), .reached)
    }

    func testZeroOrNegativeLimitIsNoLimit() {
        // 上限 OFF は nil で表すが、0・負数が紛れても「上限なし」として扱う
        XCTAssertEqual(KeepLimit.status(keptCount: 0, limit: 0), .noLimit)
        XCTAssertEqual(KeepLimit.status(keptCount: 5, limit: 0), .noLimit)
        XCTAssertEqual(KeepLimit.status(keptCount: 5, limit: -3), .noLimit)
        XCTAssertNil(KeepLimit.remaining(keptCount: 0, limit: 0))
    }

    func testStatusUsesKeptCountNotTotal() {
        // 総数10でもリリース3ならキープ7 → 上限10には未到達
        let tripID = UUID()
        let sp = UUID()
        var hits = (0..<7).map { makeHit(tripID: tripID, speciesID: sp, at: TimeInterval($0 * 100)) }
        hits += (0..<3).map { makeHit(tripID: tripID, speciesID: sp, at: TimeInterval(1000 + $0 * 100), kept: false) }
        XCTAssertEqual(CatchStats.totalCount(hits), 10)
        XCTAssertEqual(KeepLimit.status(hits: hits, limit: 10), .under)
    }
}

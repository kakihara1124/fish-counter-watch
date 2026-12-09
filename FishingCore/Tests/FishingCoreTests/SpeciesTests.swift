import XCTest
@testable import FishingCore

final class SpeciesPresetsTests: XCTestCase {

    func testJapanPresetHas18SpeciesInDefinedOrder() {
        let names = SpeciesPresets.japan.map(\.name)
        XCTAssertEqual(names.count, 18)
        XCTAssertEqual(names.first, "サワラ")
        XCTAssertEqual(names.last, "イシダイ")
        XCTAssertEqual(Set(names).count, 18, "重複した魚種名がないこと")
        XCTAssertEqual(SpeciesPresets.japan.map(\.sortOrder), Array(0..<18))
    }

    func testMakeJapanSpecies() {
        let species = SpeciesPresets.makeJapanSpecies()
        XCTAssertEqual(species.count, 18)
        XCTAssertTrue(species.allSatisfy { $0.regionPresetID == SpeciesPresets.japanRegionID })
        XCTAssertTrue(species.allSatisfy { !$0.isLogicallyDeleted })
    }
}

final class SpeciesOrderingTests: XCTestCase {

    func testFrequencyOrderUsesCatchCounts() {
        let aji = Species(name: "アジ", sortOrder: 1)
        let sawara = Species(name: "サワラ", sortOrder: 0)
        let counts = [aji.id: 33, sawara.id: 9]
        let sorted = SpeciesOrdering.sorted([sawara, aji], counts: counts, mode: .frequency)
        XCTAssertEqual(sorted.map(\.name), ["アジ", "サワラ"])
    }

    func testDeletedSpeciesAreExcluded() {
        let aji = Species(name: "アジ", sortOrder: 1)
        aji.isLogicallyDeleted = true
        let sawara = Species(name: "サワラ", sortOrder: 0)
        let sorted = SpeciesOrdering.sorted([sawara, aji], counts: [:], mode: .manual)
        XCTAssertEqual(sorted.map(\.name), ["サワラ"])
    }

    func testNameOrderIsJapaneseSyllabaryOrder() {
        // 50音順（.name モード）。設定で切替できる決定事項のため最低限を固定する
        let tai = Species(name: "タイ", sortOrder: 0)
        let aji = Species(name: "アジ", sortOrder: 1)
        let sawara = Species(name: "サワラ", sortOrder: 2)
        let sorted = SpeciesOrdering.sorted([tai, sawara, aji], counts: [:], mode: .name)
        XCTAssertEqual(sorted.map(\.name), ["アジ", "サワラ", "タイ"])
    }

    func testManualOrderUsesSortOrder() {
        let aji = Species(name: "アジ", sortOrder: 1)
        let sawara = Species(name: "サワラ", sortOrder: 0)
        let sorted = SpeciesOrdering.sorted([aji, sawara], counts: [:], mode: .manual)
        XCTAssertEqual(sorted.map(\.name), ["サワラ", "アジ"])
    }
}

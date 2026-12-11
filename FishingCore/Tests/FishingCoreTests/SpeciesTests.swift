import XCTest
@testable import FishingCore

final class SpeciesPresetsTests: XCTestCase {

    func testJapanPresetHas3SpeciesInDefinedOrder() {
        // 2026-12-12 ユーザー指示: プリセットはアジ・マダイ・アオリイカの3種。
        let names = SpeciesPresets.japan.map(\.name)
        XCTAssertEqual(names, ["アジ", "マダイ", "アオリイカ"])
        XCTAssertEqual(Set(names).count, 3, "重複した魚種名がないこと")
        XCTAssertEqual(SpeciesPresets.japan.map(\.sortOrder), Array(0..<3))
    }

    func testMakeJapanSpecies() {
        let species = SpeciesPresets.makeJapanSpecies()
        XCTAssertEqual(species.count, 3)
        XCTAssertTrue(species.allSatisfy { $0.regionPresetID == SpeciesPresets.japanRegionID })
        XCTAssertTrue(species.allSatisfy { !$0.isLogicallyDeleted })
    }

    func testJapanLegacyKeepsOld18NamesForMigration() {
        // 移行措置の名寄せ用に、旧18種のリストは定義として残す。
        let legacy = SpeciesPresets.japanLegacy
        XCTAssertEqual(legacy.count, 18)
        XCTAssertEqual(Set(legacy.map(\.name)).count, 18)
        XCTAssertTrue(SpeciesPresets.japanLegacyNames.contains("サワラ"))
        XCTAssertTrue(SpeciesPresets.japanLegacyNames.contains("カワハギ"))
        // 新3種のうち旧リストに無いのはマダイとアオリイカ（アジは旧にもある）
        XCTAssertEqual(
            Set(SpeciesPresets.japan.map(\.name)).subtracting(SpeciesPresets.japanLegacyNames),
            ["マダイ", "アオリイカ"]
        )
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

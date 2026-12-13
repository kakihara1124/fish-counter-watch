import XCTest
import SwiftData
@testable import FishingCore

final class TripRepositoryTests: XCTestCase {

    private var context: ModelContext!
    private var repository: TripRepository!

    override func setUpWithError() throws {
        context = try makeInMemoryContext()
        repository = TripRepository(context: context)
    }

    override func tearDown() {
        context = nil
        repository = nil
    }

    // MARK: - 釣行の開始・復元・終了

    func testStartTripIsRestoredAsActiveTrip() throws {
        let trip = try repository.startTrip(kind: .boat, keepLimit: 10)
        let restored = try repository.activeTrip()
        XCTAssertEqual(restored?.id, trip.id)
        XCTAssertEqual(restored?.state, .active)
        XCTAssertEqual(restored?.keepLimit, 10)
    }

    func testFinishTripClearsActiveTrip() throws {
        let trip = try repository.startTrip()
        let finished = try repository.finishTrip(tripID: trip.id)
        XCTAssertEqual(finished?.state, .finished)
        XCTAssertNotNil(finished?.endedAt)
        XCTAssertNil(try repository.activeTrip())
    }

    func testDeleteTripIsLogical() throws {
        let trip = try repository.startTrip()
        try repository.deleteTrip(tripID: trip.id)
        XCTAssertNil(try repository.activeTrip())
        XCTAssertEqual(try repository.allTrips().count, 0)
        let includingDeleted = try repository.allTrips(includeDeleted: true)
        XCTAssertEqual(includingDeleted.count, 1)
        XCTAssertTrue(includingDeleted[0].isLogicallyDeleted)
    }

    // MARK: - +1 / Undo / リリース

    func testAddHitCountsAndCurrentSpecies() throws {
        let trip = try repository.startTrip()
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")

        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))
        try repository.addHit(tripID: trip.id, speciesID: aji.id, caughtAt: Date(timeIntervalSince1970: 300))

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 3)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: sawara.id), 2)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: aji.id), 1)
        // 現在魚種は最後のヒット（アジ）から復元される
        XCTAssertEqual(try repository.currentSpeciesID(forTrip: trip.id), aji.id)
    }

    func testUndoLogicallyDeletesLastHit() throws {
        let trip = try repository.startTrip()
        let sawara = try repository.addSpecies(name: "サワラ")
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        let second = try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))

        let undone = try repository.undoLastHit(tripID: trip.id)
        XCTAssertEqual(undone?.id, second.id)
        XCTAssertEqual(undone?.isLogicallyDeleted, true)

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(hits.count, 2, "物理削除はされずレコードは残る")
        XCTAssertEqual(CatchStats.totalCount(hits), 1, "有効な総数は1になる")

        // 連続 Undo で全件遡れる
        let undone2 = try repository.undoLastHit(tripID: trip.id)
        XCTAssertNotNil(undone2)
        XCTAssertNil(try repository.undoLastHit(tripID: trip.id))
    }

    func testReleaseToggleKeepsTotalChangesKept() throws {
        let trip = try repository.startTrip(keepLimit: 1)
        let sawara = try repository.addSpecies(name: "サワラ")
        let hit = try repository.addHit(tripID: trip.id, speciesID: sawara.id)

        try repository.setHitKept(hitID: hit.id, isKept: false)
        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 1, "総数は変わらない")
        XCTAssertEqual(CatchStats.keptCount(hits), 0, "キープ数だけ減る")
        XCTAssertEqual(KeepLimit.status(keptCount: CatchStats.keptCount(hits), limit: trip.keepLimit), .under)

        try repository.setHitKept(hitID: hit.id, isKept: true)
        let hits2 = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.keptCount(hits2), 1)
    }

    // MARK: - リリース+1（addHit(isKept: false)）

    /// リリース+1 は総数だけを増やし、キープ数と上限ステータスは進めない
    /// （Watch の常時表示リリースボタンの意味論。W5 到達判定の誤発防止）。
    func testReleaseHitIncrementsTotalButNotKeptOrLimitStatus() throws {
        let trip = try repository.startTrip(keepLimit: 5)
        let sawara = try repository.addSpecies(name: "サワラ")

        try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            caughtAt: Date(timeIntervalSince1970: 100))
        let release = try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            caughtAt: Date(timeIntervalSince1970: 200), isKept: false)
        XCTAssertFalse(release.isKept)

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 2, "総数は +1 される")
        XCTAssertEqual(CatchStats.keptCount(hits), 1, "キープ数は不変")
        XCTAssertEqual(CatchStats.releasedCount(hits), 1)
        XCTAssertEqual(
            KeepLimit.status(hits: hits, limit: trip.keepLimit), .under,
            "リリースでは上限ステータスが進まない")
    }

    /// 上限到達直前（接近）でも、リリース+1 を繰り返して総数が上限を
    /// 超えても到達にはならない（W5 相当の到達判定が誤発しないこと）。
    func testReleaseHitsNeverTriggerLimitReached() throws {
        let trip = try repository.startTrip(keepLimit: 5)
        let sawara = try repository.addSpecies(name: "サワラ")

        // キープ4匹 = 上限の80%で接近（到達直前）。
        for i in 0..<4 {
            try repository.addHit(
                tripID: trip.id, speciesID: sawara.id,
                caughtAt: Date(timeIntervalSince1970: Double(100 + i * 100)))
        }
        var hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(
            KeepLimit.status(hits: hits, limit: trip.keepLimit), .approaching)

        // リリースを3匹追加すると総数7匹（上限5超）になるが、
        // キープ数は4のままなので到達判定は発火しない。
        for i in 0..<3 {
            try repository.addHit(
                tripID: trip.id, speciesID: sawara.id,
                caughtAt: Date(timeIntervalSince1970: Double(600 + i * 100)),
                isKept: false)
        }
        hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 7)
        XCTAssertEqual(CatchStats.keptCount(hits), 4)
        XCTAssertEqual(
            KeepLimit.status(hits: hits, limit: trip.keepLimit), .approaching,
            "総数が上限を超えてもキープ数が到達していなければ .reached にならない")
    }

    /// Undo でリリースヒットが取り消せること（総数だけが戻り、
    /// キープ数は変わらない）。
    func testUndoRemovesReleaseHit() throws {
        let trip = try repository.startTrip(keepLimit: 5)
        let sawara = try repository.addSpecies(name: "サワラ")

        try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            caughtAt: Date(timeIntervalSince1970: 100))
        let release = try repository.addHit(
            tripID: trip.id, speciesID: sawara.id,
            caughtAt: Date(timeIntervalSince1970: 200), isKept: false)

        let undone = try repository.undoLastHit(tripID: trip.id)
        XCTAssertEqual(undone?.id, release.id, "最後のヒット（リリース）が Undo 対象になる")
        XCTAssertEqual(undone?.isKept, false)

        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 1, "リリース分が取り消され総数が戻る")
        XCTAssertEqual(CatchStats.keptCount(hits), 1, "キープ数は変わらない")
        XCTAssertEqual(CatchStats.releasedCount(hits), 0)
    }

    // MARK: - 魚種マスタ

    func testAddSpeciesDeduplicatesByName() throws {
        let first = try repository.addSpecies(name: "タイ")
        let second = try repository.addSpecies(name: "タイ")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(try repository.speciesCandidates().count, 1)
    }

    /// Watch で作った魚種が同期で iPhone に届くことの担保:
    /// addSpecies が `.species` ペイロード（ID・名前が一致）を1件だけ発火する。
    func testAddSpeciesEmitsSyncSnapshot() throws {
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        let species = try repository.addSpecies(name: "タイ")

        XCTAssertEqual(payloads.count, 1)
        guard case .species(let dto) = try XCTUnwrap(payloads.first) else {
            XCTFail("addSpecies が .species ペイロードを発火しませんでした: \(payloads)")
            return
        }
        XCTAssertEqual(dto.id, species.id)
        XCTAssertEqual(dto.name, "タイ")
    }

    func testRenameSpeciesAppliesToHistoryByID() throws {
        let species = try repository.addSpecies(name: "タイ")
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: species.id)

        try repository.renameSpecies(id: species.id, to: "マダイ")
        // Hit は ID 参照のため、名前解決は新しい名前を返す（過去記録にも反映）
        XCTAssertEqual(try repository.speciesName(id: species.id), "マダイ")
    }

    func testDeleteSpeciesLeavesCandidatesButNameStillResolves() throws {
        let species = try repository.addSpecies(name: "タイ")
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: species.id)

        try repository.deleteSpecies(id: species.id)
        XCTAssertEqual(try repository.speciesCandidates().count, 0, "候補からは外れる")
        XCTAssertEqual(try repository.speciesName(id: species.id), "タイ", "履歴表示の名前は解決できる")
    }

    func testSeedPresetsIsIdempotentAndDoesNotResurrectDeleted() throws {
        let inserted = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(inserted.count, 3)
        XCTAssertEqual(try repository.speciesCandidates().count, 3)

        // 2回目は重複投入しない
        let second = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(second.count, 0)

        // ユーザーが消した魚種は再投入で復活しない
        let madai = try repository.speciesCandidates().first { $0.name == "マダイ" }
        let madaiID = try XCTUnwrap(madai).id
        try repository.deleteSpecies(id: madaiID)
        let third = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(third.count, 0)
        XCTAssertEqual(try repository.speciesCandidates().count, 2)
    }

    /// 項目7の移行措置（旧）: プリセット由来・未使用の魚種だけが論理削除され、
    /// 実績のあるプリセット魚種とカスタム魚種は残る。
    /// 対象は旧18種プリセットが入った状態なので、投入は旧リストで行う。
    func testDeleteUnusedPresetSpeciesKeepsUsedAndCustomSpecies() throws {
        _ = try repository.seedSpeciesPresets(SpeciesPresets.japanLegacy, regionPresetID: SpeciesPresets.japanRegionID)
        let custom = try repository.addSpecies(name: "自家製魚種")

        // サワラにだけ実績を作る
        let sawara = try XCTUnwrap(try repository.speciesCandidates().first { $0.name == "サワラ" })
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: sawara.id)

        // ホウボウは実績ゼロだが、別の釣行の現在魚種（本命）として参照中。
        // 現在魚種として使われている魚種は「未使用」に含めない（レビュー 中）。
        let houbou = try XCTUnwrap(try repository.speciesCandidates().first { $0.name == "ホウボウ" })
        _ = try repository.startTrip(currentSpeciesID: houbou.id)

        let removed = try repository.deleteUnusedPresetSpecies(regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(removed.count, 16, "未使用プリセット16種が対象（実績あり・現在魚種は除外）")

        let remainingNames = Set(try repository.speciesCandidates().map(\.name))
        XCTAssertEqual(remainingNames, ["サワラ", "ホウボウ", "自家製魚種"])
        XCTAssertEqual(try repository.speciesName(id: custom.id), "自家製魚種")

        // 冪等: 2回目は対象なし
        let second = try repository.deleteUnusedPresetSpecies(regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(second.count, 0)
    }

    // MARK: - プリセット改定（18種 → 3種）の移行措置

    /// 新規インストール相当（空のストア）では、新3種の投入だけが行われる。
    func testReviseJapanPresetsOnEmptyStoreSeedsOnlyThree() throws {
        let result = try repository.reviseJapanPresets()
        XCTAssertEqual(result.deleted.count, 0)
        XCTAssertEqual(Set(result.restored.map(\.name)), ["アジ", "マダイ", "アオリイカ"])
        XCTAssertEqual(
            Set(try repository.speciesCandidates().map(\.name)),
            ["アジ", "マダイ", "アオリイカ"]
        )
        XCTAssertTrue(try repository.speciesCandidates().allSatisfy {
            $0.regionPresetID == SpeciesPresets.japanRegionID
        })
    }

    /// 旧18種が入った状態からの移行: 新3種に含まれない旧プリセットは
    /// ヒット実績があっても論理削除され、カスタム魚種は残る。
    /// 削除された魚種でも履歴の名前解決とヒット自体は残る。
    func testReviseJapanPresetsRemovesLegacySpeciesEvenWithHits() throws {
        _ = try repository.seedSpeciesPresets(SpeciesPresets.japanLegacy, regionPresetID: SpeciesPresets.japanRegionID)
        let custom = try repository.addSpecies(name: "自家製魚種")

        // カワハギ（旧プリセット・新3種に含まれない）に実績を作る
        let kawahagi = try XCTUnwrap(try repository.speciesCandidates().first { $0.name == "カワハギ" })
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: kawahagi.id)
        try repository.addHit(tripID: trip.id, speciesID: kawahagi.id)

        let result = try repository.reviseJapanPresets()

        // 削除対象は旧18種のうち新3種と重なるアジを除いた17種。
        // 復活・作成はマダイとアオリイカの2種。アジは有効なまま残るが、
        // 並び順が旧リストの値（1）のため新リスト（0）に正規化され、
        // restored に含まれる（独立レビュー 中-1）。
        XCTAssertEqual(result.deleted.count, 17)
        XCTAssertEqual(Set(result.restored.map(\.name)), ["アジ", "マダイ", "アオリイカ"])
        let presetOrders = try repository.speciesCandidates()
            .filter { $0.regionPresetID == SpeciesPresets.japanRegionID }
            .map(\.sortOrder)
        XCTAssertEqual(Set(presetOrders), [0, 1, 2], "プリセットの並び順が重複しないこと")
        let deletedNames = Set(result.deleted.map(\.name))
        XCTAssertTrue(deletedNames.contains("カワハギ"))
        XCTAssertTrue(deletedNames.contains("サワラ"))
        XCTAssertFalse(deletedNames.contains("アジ"))

        let remainingNames = Set(try repository.speciesCandidates().map(\.name))
        XCTAssertEqual(remainingNames, ["アジ", "マダイ", "アオリイカ", "自家製魚種"])
        XCTAssertEqual(try repository.speciesName(id: custom.id), "自家製魚種")

        // 履歴は壊れない: 名前が引けて、ヒットも有効なまま残る
        XCTAssertEqual(try repository.speciesName(id: kawahagi.id), "カワハギ")
        XCTAssertEqual(try repository.allValidHits().filter { $0.speciesID == kawahagi.id }.count, 2)
    }

    /// v1移行を経た実機の状態（未使用プリセットは削除済み・実績のある
    /// 旧プリセットだけが残っている）でも、本移行が正しく走る:
    /// アジは同じ ID で復活し、マダイ・アオリイカが新規に入り、
    /// 実績のあるサワラ・カワハギは消える。
    func testReviseJapanPresetsAfterV1Migration() throws {
        _ = try repository.seedSpeciesPresets(SpeciesPresets.japanLegacy, regionPresetID: SpeciesPresets.japanRegionID)
        let ajiBefore = try XCTUnwrap(try repository.speciesCandidates().first { $0.name == "アジ" })
        let sawara = try XCTUnwrap(try repository.speciesCandidates().first { $0.name == "サワラ" })
        let kawahagi = try XCTUnwrap(try repository.speciesCandidates().first { $0.name == "カワハギ" })
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: sawara.id)
        try repository.addHit(tripID: trip.id, speciesID: kawahagi.id)

        // v1移行（未使用プリセットの整理）を先に実行した状態を再現
        _ = try repository.deleteUnusedPresetSpecies(regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertNil(try repository.speciesCandidates().first { $0.name == "アジ" })

        let result = try repository.reviseJapanPresets()
        let remaining = try repository.speciesCandidates()
        XCTAssertEqual(Set(remaining.map(\.name)), ["アジ", "マダイ", "アオリイカ"])
        // アジは新規作成ではなく、v1で消えた個体が同じ ID で復活する
        let revivedAji = try XCTUnwrap(remaining.first { $0.name == "アジ" })
        XCTAssertEqual(revivedAji.id, ajiBefore.id)
        XCTAssertTrue(result.restored.contains { $0.id == ajiBefore.id })
        XCTAssertEqual(Set(result.deleted.map(\.name)), ["サワラ", "カワハギ"])
    }

    /// ユーザーが自分で追加した同名魚種（新プリセットと同名）は、
    /// プリセットとして二重に作らず、そのまま使う。
    func testReviseJapanPresetsKeepsUserAddedSpeciesWithSameName() throws {
        let customMadai = try repository.addSpecies(name: "マダイ")
        XCTAssertNil(customMadai.regionPresetID)

        let result = try repository.reviseJapanPresets()
        let candidates = try repository.speciesCandidates()
        XCTAssertEqual(candidates.filter { $0.name == "マダイ" }.count, 1)
        XCTAssertEqual(candidates.first { $0.name == "マダイ" }?.id, customMadai.id)
        XCTAssertFalse(result.restored.contains { $0.name == "マダイ" })
        XCTAssertEqual(Set(candidates.map(\.name)), ["アジ", "マダイ", "アオリイカ"])
    }

    /// ユーザーが自分で追加した魚種は、旧プリセットと同名でも消えない
    /// （名前一致だけで消す事故の防止。独立レビュー 中-2）。
    func testReviseJapanPresetsKeepsCustomSpeciesNamedLikeLegacyPreset() throws {
        let customSawara = try repository.addSpecies(name: "サワラ")
        let customKawahagi = try repository.addSpecies(name: "カワハギ")
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: customSawara.id)

        let result = try repository.reviseJapanPresets()
        XCTAssertFalse(result.deleted.contains { $0.id == customSawara.id })
        XCTAssertFalse(result.deleted.contains { $0.id == customKawahagi.id })
        let remainingNames = Set(try repository.speciesCandidates().map(\.name))
        XCTAssertTrue(remainingNames.contains("サワラ"))
        XCTAssertTrue(remainingNames.contains("カワハギ"))
    }

    /// 新プリセットと同名のカスタム魚種が論理削除済みだけの場合は、
    /// ユーザーの削除を尊重して復活も新規作成もしない（独立レビュー 中-2）。
    func testReviseJapanPresetsDoesNotReviveDeletedCustomSpecies() throws {
        let customMadai = try repository.addSpecies(name: "マダイ")
        _ = try repository.deleteSpecies(id: customMadai.id)

        _ = try repository.reviseJapanPresets()
        XCTAssertNil(try repository.speciesCandidates().first { $0.name == "マダイ" })
        XCTAssertEqual(try repository.speciesName(id: customMadai.id), "マダイ", "レコード自体は残る")
    }

    /// 冪等: 2回目の移行では何も変わらない。
    func testReviseJapanPresetsIsIdempotent() throws {
        _ = try repository.seedSpeciesPresets(SpeciesPresets.japanLegacy, regionPresetID: SpeciesPresets.japanRegionID)
        _ = try repository.reviseJapanPresets()
        let second = try repository.reviseJapanPresets()
        XCTAssertEqual(second.deleted.count, 0)
        XCTAssertEqual(second.restored.count, 0)
        XCTAssertEqual(
            Set(try repository.speciesCandidates().map(\.name)),
            ["アジ", "マダイ", "アオリイカ"]
        )
    }

    // MARK: - 場所の後付け

    func testAssignPlace() throws {
        let trip = try repository.startTrip(latitude: 35.0, longitude: 139.0)
        let place = try repository.createPlace(name: "博多湾", latitude: trip.latitude, longitude: trip.longitude)
        try repository.assignPlace(placeID: place.id, toTrip: trip.id)
        XCTAssertEqual(try repository.trip(id: trip.id)?.placeID, place.id)

        try repository.assignPlace(placeID: nil, toTrip: trip.id)
        XCTAssertNil(try repository.trip(id: trip.id)?.placeID)
    }

    /// 項目30: 割り当て／解除のたびに placeAssignedAt が updatedAt と
    /// 同じ時刻で進むこと（placeID のフィールド単位 LWW の基準時刻）。
    func testAssignPlaceStampsPlaceAssignedAt() throws {
        let trip = try repository.startTrip()
        XCTAssertNil(try repository.trip(id: trip.id)?.placeAssignedAt)

        let place = try repository.createPlace(name: "博多湾")
        try repository.assignPlace(placeID: place.id, toTrip: trip.id)
        let assigned = try repository.trip(id: trip.id)
        XCTAssertNotNil(assigned?.placeAssignedAt)
        XCTAssertEqual(assigned?.placeAssignedAt, assigned?.updatedAt)

        try repository.assignPlace(placeID: nil, toTrip: trip.id)
        let unset = try repository.trip(id: trip.id)
        XCTAssertNil(unset?.placeID)
        XCTAssertEqual(unset?.placeAssignedAt, unset?.updatedAt)
        // 解除後もスタンプが存在し、割り当て時より後退しないこと
        // （レビュー小-6: nil 混入で検証が空転しない形に固定）。
        let assignedStamp = try XCTUnwrap(assigned?.placeAssignedAt)
        let unsetStamp = try XCTUnwrap(unset?.placeAssignedAt)
        XCTAssertGreaterThanOrEqual(unsetStamp, assignedStamp)
    }

    // MARK: - 場所の find-or-create（項目28）

    func testFindOrCreatePlaceReusesExistingWithSameName() throws {
        let existing = try repository.createPlace(name: "東京湾", latitude: 35.0, longitude: 139.0)
        let found = try repository.findOrCreatePlace(name: "東京湾", latitude: 36.0, longitude: 140.0)
        XCTAssertEqual(found.id, existing.id)
        // 重複作成されていないこと（有効な場所は1件だけ）。
        XCTAssertEqual(try repository.places().count, 1)
        // 既存の代表点は上書きされない。
        XCTAssertEqual(found.latitude, 35.0)
        XCTAssertEqual(found.longitude, 139.0)
    }

    /// 同名の有効な場所が複数ある場合（項目28以前は同名でも常時新規作成
    /// していたため実機に存在し得る）、再利用先は `createdAt` 最古のものに
    /// 決定的に固定され、3件目は作られない（レビュー中-1）。
    func testFindOrCreatePlaceReusesOldestAmongSameNameDuplicates() throws {
        // 作成順と createdAt の順序を意図的にずらし、ソートなしフェッチの
        // 返却順に依存しないことを固定する。
        let newer = try repository.createPlace(name: "東京湾")
        newer.createdAt = Date(timeIntervalSince1970: 2_000)
        let older = try repository.createPlace(name: "東京湾")
        older.createdAt = Date(timeIntervalSince1970: 1_000)
        try context.save()

        let found = try repository.findOrCreatePlace(name: "東京湾")
        XCTAssertEqual(found.id, older.id)
        // 3件目は作られず、有効な同名の場所は元の2件のまま。
        XCTAssertEqual(try repository.places().count, 2)
        XCTAssertEqual(
            Set(try repository.places().map(\.id)),
            Set([newer.id, older.id])
        )
    }

    func testFindOrCreatePlaceCreatesNewForNewName() throws {
        let created = try repository.findOrCreatePlace(name: "相模湾", latitude: 35.2, longitude: 139.3)
        XCTAssertEqual(created.name, "相模湾")
        XCTAssertEqual(created.latitude, 35.2)
        XCTAssertEqual(created.longitude, 139.3)
        XCTAssertEqual(try repository.places().map(\.id), [created.id])
    }

    func testFindOrCreatePlaceDoesNotReuseLogicallyDeleted() throws {
        let deleted = try repository.createPlace(name: "鹿島灘")
        deleted.isLogicallyDeleted = true
        try context.save()

        let created = try repository.findOrCreatePlace(name: "鹿島灘")
        XCTAssertNotEqual(created.id, deleted.id)
        XCTAssertFalse(created.isLogicallyDeleted)
        // 有効な場所としては新規作成された1件だけが見える。
        XCTAssertEqual(try repository.places().map(\.id), [created.id])
    }

    // MARK: - 同期イベントの発火

    func testRepositoryEmitsSyncPayloads() throws {
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        let trip = try repository.startTrip()
        let species = try repository.addSpecies(name: "サワラ")
        let hit = try repository.addHit(tripID: trip.id, speciesID: species.id)
        try repository.setHitKept(hitID: hit.id, isKept: false)
        try repository.undoLastHit(tripID: trip.id)
        try repository.finishTrip(tripID: trip.id)

        // startTrip(trip) / addSpecies(species) / addHit(hit) /
        // addHit に伴う現在魚種の更新(trip) / setKept(hit) / undo(hit) / finish(trip)
        XCTAssertEqual(payloads.count, 7)
        XCTAssertEqual(payloads[0].recordID, trip.id)
        XCTAssertEqual(payloads[1].recordID, species.id)
        XCTAssertEqual(payloads[2].recordID, hit.id)
        XCTAssertEqual(payloads[3].recordID, trip.id, "+1 で現在魚種が変わると Trip も流れる")
        XCTAssertEqual(payloads[4].recordID, hit.id)
        XCTAssertEqual(payloads[5].recordID, hit.id)
        XCTAssertTrue(payloads[5].isLogicallyDeleted, "Undo は論理削除済みスナップショットとして流れる")
        XCTAssertEqual(payloads[6].recordID, trip.id)
    }

    // MARK: - 状態ガード（レビュー 1-4 / 1-5）

    func testFinishTripIsIdempotent() throws {
        let trip = try repository.startTrip()
        let first = try repository.finishTrip(tripID: trip.id, endedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(first?.endedAt, Date(timeIntervalSince1970: 1_000))

        // 二重終了しても endedAt は上書きされず、釣行時間は延びない
        let second = try repository.finishTrip(tripID: trip.id, endedAt: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(second?.state, .finished)
        XCTAssertEqual(second?.endedAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(try repository.trip(id: trip.id)?.endedAt, Date(timeIntervalSince1970: 1_000))
    }

    func testAddHitRejectsMissingAndDeletedTrip() throws {
        let species = try repository.addSpecies(name: "サワラ")

        // 存在しない Trip には孤児 Hit を作らない
        XCTAssertThrowsError(try repository.addHit(tripID: UUID(), speciesID: species.id)) { error in
            guard case .tripNotFound = error as? RepositoryError else {
                return XCTFail("tripNotFound を期待した: \(error)")
            }
        }

        // 論理削除済み Trip への追加は拒否する
        let trip = try repository.startTrip()
        try repository.deleteTrip(tripID: trip.id)
        XCTAssertThrowsError(try repository.addHit(tripID: trip.id, speciesID: species.id)) { error in
            guard case .tripDeleted = error as? RepositoryError else {
                return XCTFail("tripDeleted を期待した: \(error)")
            }
        }
        XCTAssertEqual(try repository.hits(tripID: trip.id).count, 0)
    }

    func testAddHitRejectsFinishedTripExceptManual() throws {
        let species = try repository.addSpecies(name: "サワラ")
        let trip = try repository.startTrip()
        try repository.finishTrip(tripID: trip.id)

        // 終了済み Trip への通常の +1 は拒否する
        XCTAssertThrowsError(try repository.addHit(tripID: trip.id, speciesID: species.id, origin: .watch)) { error in
            guard case .tripNotActive = error as? RepositoryError else {
                return XCTFail("tripNotActive を期待した: \(error)")
            }
        }
        XCTAssertThrowsError(try repository.addHit(tripID: trip.id, speciesID: species.id, origin: .phone)) { error in
            guard case .tripNotActive = error as? RepositoryError else {
                return XCTFail("tripNotActive を期待した: \(error)")
            }
        }

        // 事後修正（manual）は終了済み Trip でも許可する（§3.5 の前提）
        let manual = try repository.addHit(tripID: trip.id, speciesID: species.id, origin: .manual)
        XCTAssertEqual(manual.origin, .manual)
        XCTAssertEqual(CatchStats.totalCount(try repository.hits(tripID: trip.id)), 1)
    }

    // MARK: - 現在魚種の永続化（レビュー 1-1）

    func testSetCurrentSpeciesBeforeFirstHit() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")
        let trip = try repository.startTrip(currentSpeciesID: sawara.id)

        // 切替（まだ1匹も釣っていない状態）
        try repository.setCurrentSpecies(tripID: trip.id, speciesID: aji.id)
        // ヒットが無くても選択が復元される（従来の導出方式では失われていた）
        XCTAssertEqual(try repository.currentSpeciesID(forTrip: trip.id), aji.id)

        // +1 した魚種が現在魚種になる
        try repository.addHit(tripID: trip.id, speciesID: sawara.id)
        XCTAssertEqual(try repository.currentSpeciesID(forTrip: trip.id), sawara.id)
    }

    func testCurrentSpeciesIsNotRewoundByUndo() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")
        let trip = try repository.startTrip()
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        try repository.setCurrentSpecies(tripID: trip.id, speciesID: aji.id)

        // Undo で最後の Hit（サワラ）が消えても、選択中の魚種はアジのまま
        try repository.undoLastHit(tripID: trip.id)
        XCTAssertEqual(try repository.currentSpeciesID(forTrip: trip.id), aji.id)
    }

    // MARK: - 事後修正 API（レビュー 1-2）

    func testDeleteHitArbitrary() throws {
        let trip = try repository.startTrip()
        let sawara = try repository.addSpecies(name: "サワラ")
        let first = try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))

        // 最後ではない任意の1件を消せる
        let deleted = try repository.deleteHit(hitID: first.id)
        XCTAssertEqual(deleted?.isLogicallyDeleted, true)
        XCTAssertEqual(CatchStats.totalCount(try repository.hits(tripID: trip.id)), 1)

        // 削除済みへの再削除は no-op
        XCTAssertNil(try repository.deleteHit(hitID: first.id))
    }

    func testSetHitSpeciesAndSize() throws {
        let trip = try repository.startTrip()
        let sawara = try repository.addSpecies(name: "サワラ")
        let aji = try repository.addSpecies(name: "アジ")
        let hit = try repository.addHit(tripID: trip.id, speciesID: sawara.id)

        try repository.setHitSpecies(hitID: hit.id, speciesID: aji.id)
        try repository.setHitSize(hitID: hit.id, sizeCm: 62.5)
        let updated = try repository.hit(id: hit.id)
        XCTAssertEqual(updated?.speciesID, aji.id)
        XCTAssertEqual(updated?.sizeCm, 62.5)
        // 内訳だけが移り、総数は変わらない
        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: aji.id), 1)
        XCTAssertEqual(CatchStats.count(hits, forSpecies: sawara.id), 0)

        // サイズは nil で未記録に戻せる
        try repository.setHitSize(hitID: hit.id, sizeCm: nil)
        XCTAssertNil(try repository.hit(id: hit.id)?.sizeCm)
    }

    func testReleaseMostRecentKeptHit() throws {
        let trip = try repository.startTrip(keepLimit: 10)
        let sawara = try repository.addSpecies(name: "サワラ")
        try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        let second = try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))
        let third = try repository.addHit(tripID: trip.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 300))
        // 3匹目は最初からリリース済み
        try repository.setHitKept(hitID: third.id, isKept: false)

        // リリース対象は「直近のキープ中」＝2匹目（3匹目は既にリリース済み）
        let released = try repository.releaseMostRecentKeptHit(tripID: trip.id)
        XCTAssertEqual(released?.id, second.id)
        XCTAssertEqual(released?.isKept, false)
        let hits = try repository.hits(tripID: trip.id)
        XCTAssertEqual(CatchStats.totalCount(hits), 3, "総数は変わらない")
        XCTAssertEqual(CatchStats.keptCount(hits), 1, "キープ数だけ減る")

        // 残りのキープ中を放すと、次は対象なし
        try repository.releaseMostRecentKeptHit(tripID: trip.id)
        XCTAssertNil(try repository.releaseMostRecentKeptHit(tripID: trip.id))
    }

    func testUpdateTripKindChangesKindAndEmitsSync() throws {
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }
        let trip = try repository.startTrip()
        XCTAssertEqual(trip.kind, .boat)

        // 履歴詳細での付け直し（船 → 管理釣り場）
        let updated = try repository.updateTripKind(tripID: trip.id, kind: .pond)
        XCTAssertEqual(updated?.kind, .pond)
        XCTAssertEqual(try repository.trip(id: trip.id)?.kind, .pond)
        XCTAssertTrue(payloads.contains { if case .trip(let dto) = $0 { return dto.kind == .pond } else { return false } })

        // 削除済み Trip への変更は no-op
        try repository.deleteTrip(tripID: trip.id)
        XCTAssertNil(try repository.updateTripKind(tripID: trip.id, kind: .shore))
    }

    func testUpdateTripMemoAndTideSnapshot() throws {
        let trip = try repository.startTrip()
        try repository.updateTripMemo(tripID: trip.id, memo: "風が強かった")
        XCTAssertEqual(try repository.trip(id: trip.id)?.memo, "風が強かった")

        // 潮汐スナップショットの後追い更新（§4.3）
        XCTAssertNil(try repository.trip(id: trip.id)?.tideSnapshot)
        let snapshot = TideSnapshot(stationID: "TK", highTide1: Date(timeIntervalSince1970: 3_600), moonAge: 14.0, tideName: "大潮")
        try repository.updateTripTideSnapshot(tripID: trip.id, snapshot: snapshot)
        XCTAssertEqual(try repository.trip(id: trip.id)?.tideSnapshot, snapshot)
    }

    // MARK: - 魚種名の一意性（レビュー 5-3）

    func testRenameSpeciesToDuplicateNameIsRejected() throws {
        let tai = try repository.addSpecies(name: "タイ")
        let aji = try repository.addSpecies(name: "アジ")

        // 既存の別魚種と同名への改名は拒否され、名前は変わらない
        XCTAssertNil(try repository.renameSpecies(id: aji.id, to: "タイ"))
        XCTAssertEqual(try repository.speciesName(id: aji.id), "アジ")

        // 自分自身の名前への改名（実質 no-op）は通る
        XCTAssertNotNil(try repository.renameSpecies(id: tai.id, to: "タイ"))
    }

    func testSeedDoesNotDuplicateManuallyAddedSpecies() throws {
        // ユーザーが手動で同名魚種を追加済みの状態でプリセットを投入しても二重にならない
        try repository.addSpecies(name: "アジ")
        let inserted = try repository.seedSpeciesPresets(SpeciesPresets.japan, regionPresetID: SpeciesPresets.japanRegionID)
        XCTAssertEqual(inserted.count, 2, "アジ以外の2種だけが投入される")
        let candidates = try repository.speciesCandidates()
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates.filter { $0.name == "アジ" }.count, 1)
    }

    // MARK: - 削除済み Trip の Hit の除外（レビュー 1-3）

    func testAllValidHitsExcludesDeletedTripHits() throws {
        let sawara = try repository.addSpecies(name: "サワラ")
        let tripA = try repository.startTrip()
        try repository.addHit(tripID: tripA.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 100))
        let tripB = try repository.startTrip()
        try repository.addHit(tripID: tripB.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 200))
        let deletedHit = try repository.addHit(tripID: tripB.id, speciesID: sawara.id, caughtAt: Date(timeIntervalSince1970: 300))
        try repository.deleteHit(hitID: deletedHit.id)

        XCTAssertEqual(try repository.allValidHits().count, 2)

        // Trip を削除しても配下 Hit のレコード自体は残るが、横断集計からは除外される
        try repository.deleteTrip(tripID: tripA.id)
        XCTAssertEqual(try repository.hits(tripID: tripA.id).count, 1, "レコードは残る")
        XCTAssertEqual(try repository.allValidHits().count, 1)
        XCTAssertEqual(try repository.allValidHits().first?.tripID, tripB.id)
    }
}

/// 再起動（新しいコンテキストで同じストアを開き直す）を模擬するテスト。
final class TripRepositoryRestartTests: XCTestCase {

    func testCurrentSpeciesSurvivesRestart() throws {
        let container = try makeInMemoryContainer()
        let context1 = ModelContext(container)
        let repository1 = TripRepository(context: context1)
        let sawara = try repository1.addSpecies(name: "サワラ")
        let aji = try repository1.addSpecies(name: "アジ")
        let trip = try repository1.startTrip(currentSpeciesID: sawara.id)
        // 切替だけして、まだ1匹も釣っていない状態で終了（＝再起動相当）
        try repository1.setCurrentSpecies(tripID: trip.id, speciesID: aji.id)

        // 新しいコンテキスト = 再起動後のリポジトリ
        let context2 = ModelContext(container)
        let repository2 = TripRepository(context: context2)
        XCTAssertEqual(try repository2.currentSpeciesID(forTrip: trip.id), aji.id,
                       "切替直後の再起動でも選択中の魚種が復元される")
        XCTAssertEqual(try repository2.activeTrip()?.id, trip.id)
    }
}

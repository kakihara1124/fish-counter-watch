import XCTest
@testable import FishingCore

/// アプリ設定の配信（レビュー 中-1）と開始時既定値・座標判定のテスト。
///
/// 対象は全て純関数／値型（FishingCore Domain）:
/// - `AppSettings` のエンコード往復と既定値
/// - `TripStartDefaults` の優先順位（配信 > ローカル前回値 > 組み込み既定）
/// - `CoordinateCapture` の妥当性判定（M7b の座標記録）
final class AppSettingsTests: XCTestCase {

    // MARK: - AppSettings の往復と既定値

    func testAppSettingsRoundTripPreservesAllFields() throws {
        let settings = AppSettings(
            keepLimitDefaultEnabled: true,
            keepLimitDefaultValue: 25,
            nightMode: .on,
            speciesSortMode: .name
        )
        let data = try XCTUnwrap(settings.encodedData())
        let decoded = try XCTUnwrap(AppSettings.decoded(from: data))
        XCTAssertEqual(decoded, settings)
    }

    func testAppSettingsDefaultsMatchSettingsScreenInitialValues() {
        let defaults = AppSettings.defaults
        XCTAssertFalse(defaults.keepLimitDefaultEnabled, "上限の既定は OFF（要件の決定）")
        XCTAssertEqual(defaults.keepLimitDefaultValue, 10)
        XCTAssertEqual(defaults.nightMode, .auto)
        XCTAssertEqual(defaults.speciesSortMode, .frequency, "並び順の既定は頻度順")
    }

    func testAppSettingsDecodedReturnsNilForGarbageData() {
        XCTAssertNil(AppSettings.decoded(from: Data("not json".utf8)))
        XCTAssertNil(AppSettings.decoded(from: Data()))
    }

    func testNightModePreferenceRawValuesMatchAppEnum() {
        // アプリ側 NightModeSetting（Shared）と相互変換する前提の固定。
        XCTAssertEqual(NightModePreference.auto.rawValue, "auto")
        XCTAssertEqual(NightModePreference.on.rawValue, "on")
        XCTAssertEqual(NightModePreference.off.rawValue, "off")
    }

    // MARK: - TripStartDefaults.defaultKind（レビュー 中-2）

    func testDefaultKindFallsBackToBoatOnFirstUse() {
        XCTAssertEqual(TripStartDefaults.defaultKind(lastUsed: nil), .boat, "初回のみ船")
    }

    func testDefaultKindInheritsLastUsedKind() {
        XCTAssertEqual(TripStartDefaults.defaultKind(lastUsed: .pond), .pond)
        XCTAssertEqual(TripStartDefaults.defaultKind(lastUsed: .shore), .shore)
        XCTAssertEqual(TripStartDefaults.defaultKind(lastUsed: .boat), .boat)
    }

    // MARK: - TripStartDefaults.initialLimit（配信優先・フォールバック）

    func testInitialLimitUsesDeliveredSettingsWhenPresent() {
        let delivered = AppSettings(
            keepLimitDefaultEnabled: true,
            keepLimitDefaultValue: 20,
            nightMode: .auto,
            speciesSortMode: .frequency
        )
        let result = TripStartDefaults.initialLimit(delivered: delivered, lastUsedValue: 7)
        XCTAssertTrue(result.enabled, "配信の ON/OFF がローカルの前回値より優先される")
        XCTAssertEqual(result.value, 20, "配信の値が前回値より優先される")
    }

    func testInitialLimitDeliveredOffOverridesLocalValue() {
        let delivered = AppSettings(
            keepLimitDefaultEnabled: false,
            keepLimitDefaultValue: 15,
            nightMode: .auto,
            speciesSortMode: .frequency
        )
        let result = TripStartDefaults.initialLimit(delivered: delivered, lastUsedValue: 7)
        XCTAssertFalse(result.enabled)
        XCTAssertEqual(result.value, 15)
    }

    func testInitialLimitWithoutDeliveryRestoresLastValueButStaysOff() {
        let result = TripStartDefaults.initialLimit(delivered: nil, lastUsedValue: 7)
        XCTAssertFalse(result.enabled, "配信が無ければ ON/OFF は毎回 OFF 既定（従来挙動）")
        XCTAssertEqual(result.value, 7, "値だけは前回値を復元する（従来挙動）")
    }

    func testInitialLimitWithoutDeliveryOrLastValueUsesTen() {
        let result = TripStartDefaults.initialLimit(delivered: nil, lastUsedValue: nil)
        XCTAssertFalse(result.enabled)
        XCTAssertEqual(result.value, 10)
    }

    func testInitialLimitClampsOutOfRangeValues() {
        let delivered = AppSettings(
            keepLimitDefaultEnabled: true,
            keepLimitDefaultValue: 0,
            nightMode: .auto,
            speciesSortMode: .frequency
        )
        XCTAssertEqual(
            TripStartDefaults.initialLimit(delivered: delivered, lastUsedValue: nil).value,
            1, "壊れた配信値でもステッパーの前提範囲（1...999）に丸める"
        )
        XCTAssertEqual(
            TripStartDefaults.initialLimit(delivered: nil, lastUsedValue: 5000).value,
            999
        )
    }

    // MARK: - KeepLimitPresentation（2026-12-10: 設定 ON の人だけ Watch に表示）

    func testKeepLimitStartRowHiddenWithoutDeliveryForEveryPlan() {
        for plan in SubscriptionPlan.allCases {
            XCTAssertEqual(
                KeepLimitPresentation.startRow(delivered: nil, plan: plan),
                .hidden,
                "設定未受信ではプランによらず W1 に上限行を出さない"
            )
        }
    }

    func testKeepLimitStartRowHiddenWhenSettingOffForEveryPlan() {
        let delivered = AppSettings(keepLimitDefaultEnabled: false, keepLimitDefaultValue: 20)
        for plan in SubscriptionPlan.allCases {
            XCTAssertEqual(
                KeepLimitPresentation.startRow(delivered: delivered, plan: plan),
                .hidden,
                "設定 OFF ではロック表示も含め W1 に上限行を出さない"
            )
        }
    }

    func testKeepLimitStartRowEditableWhenSettingOnAndPlanAllows() {
        let delivered = AppSettings(keepLimitDefaultEnabled: true, keepLimitDefaultValue: 20)
        XCTAssertEqual(KeepLimitPresentation.startRow(delivered: delivered, plan: .standard), .editable)
        XCTAssertEqual(KeepLimitPresentation.startRow(delivered: delivered, plan: .pro), .editable)
    }

    func testKeepLimitStartRowLockedWhenSettingOnButFree() {
        let delivered = AppSettings(keepLimitDefaultEnabled: true, keepLimitDefaultValue: 20)
        let row = KeepLimitPresentation.startRow(delivered: delivered, plan: .free)
        XCTAssertEqual(row, .locked)
        XCTAssertNil(
            KeepLimitPresentation.tripLimit(startRow: row, tripEnabled: true, value: 20),
            "フリーでは設定 ON でも上限付き釣行を開始できない"
        )
    }

    func testTripOnlyOffKeepsEditableRowButStartsWithoutLimit() {
        let delivered = AppSettings(keepLimitDefaultEnabled: true, keepLimitDefaultValue: 20)
        let row = KeepLimitPresentation.startRow(delivered: delivered, plan: .pro)
        XCTAssertEqual(row, .editable, "行の表示可否は釣行ごとの ON/OFF とは独立")
        XCTAssertNil(KeepLimitPresentation.tripLimit(startRow: row, tripEnabled: false, value: 20))
        XCTAssertEqual(
            KeepLimitPresentation.tripLimit(startRow: row, tripEnabled: true, value: 20),
            20,
            "同じ行のまま再度 ON に戻せる"
        )
    }

    func testHiddenRowIgnoresStaleEnabledState() {
        XCTAssertNil(KeepLimitPresentation.tripLimit(startRow: .hidden, tripEnabled: true, value: 20))
    }

    func testCounterLimitUIDependsOnlyOnSavedTripLimit() {
        XCTAssertFalse(
            KeepLimitPresentation.showsCounterLimitUI(tripKeepLimit: nil),
            "上限なし釣行では上限OFF・進捗・リリース・W5 を出さない"
        )
        XCTAssertTrue(
            KeepLimitPresentation.showsCounterLimitUI(tripKeepLimit: 10),
            "上限ありで開始した進行中釣行は、途中の設定変更によらず上限 UI を維持する"
        )
    }

    // MARK: - sortMode / effectiveSettings の解決

    func testSortModeUsesDeliveredElseFrequency() {
        let delivered = AppSettings(speciesSortMode: .name)
        XCTAssertEqual(TripStartDefaults.sortMode(delivered: delivered), .name)
        XCTAssertEqual(TripStartDefaults.sortMode(delivered: nil), .frequency)
    }

    func testEffectiveSettingsPrefersDelivered() {
        let local = AppSettings(keepLimitDefaultValue: 10)
        let delivered = AppSettings(keepLimitDefaultValue: 30)
        XCTAssertEqual(
            TripStartDefaults.effectiveSettings(delivered: delivered, local: local),
            delivered
        )
        XCTAssertEqual(
            TripStartDefaults.effectiveSettings(delivered: nil, local: local),
            local
        )
    }

    // MARK: - CoordinateCapture（M7b）

    func testCoordinateCaptureAcceptsTypicalFishingLocation() {
        // 東京湾の一点、精度 10m。
        XCTAssertTrue(CoordinateCapture.isAcceptable(
            latitude: 35.45, longitude: 139.85, horizontalAccuracy: 10
        ))
    }

    func testCoordinateCaptureAcceptsBoundaryAccuracy() {
        XCTAssertTrue(CoordinateCapture.isAcceptable(
            latitude: 35.45, longitude: 139.85,
            horizontalAccuracy: CoordinateCapture.maximumAcceptableAccuracy
        ))
    }

    func testCoordinateCaptureRejectsCoarseFix() {
        XCTAssertFalse(CoordinateCapture.isAcceptable(
            latitude: 35.45, longitude: 139.85, horizontalAccuracy: 100.1
        ))
    }

    func testCoordinateCaptureRejectsInvalidAccuracy() {
        XCTAssertFalse(CoordinateCapture.isAcceptable(
            latitude: 35.45, longitude: 139.85, horizontalAccuracy: -1
        ), "負の精度は無効な fix の印")
    }

    func testCoordinateCaptureRejectsNullIsland() {
        XCTAssertFalse(CoordinateCapture.isAcceptable(
            latitude: 0, longitude: 0, horizontalAccuracy: 5
        ), "(0, 0) は取得失敗時のダミーとして記録しない")
    }

    func testCoordinateCaptureRejectsOutOfRangeCoordinates() {
        XCTAssertFalse(CoordinateCapture.isAcceptable(
            latitude: 90.1, longitude: 139.85, horizontalAccuracy: 5
        ))
        XCTAssertFalse(CoordinateCapture.isAcceptable(
            latitude: 35.45, longitude: -180.1, horizontalAccuracy: 5
        ))
    }

    func testCoordinateCaptureValidatedReturnsCoordinateOrNil() {
        let coordinate = GeoCoordinate(latitude: 35.45, longitude: 139.85)
        XCTAssertEqual(CoordinateCapture.validated(coordinate, horizontalAccuracy: 20), coordinate)
        XCTAssertNil(CoordinateCapture.validated(coordinate, horizontalAccuracy: 500))
    }

    // MARK: - updateTripCoordinates（座標の後追い記録）

    func testUpdateTripCoordinatesStoresAndEmits() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        var payloads: [SyncPayload] = []
        repository.onRecordChange = { payloads.append($0) }

        let trip = try repository.startTrip(kind: .boat)
        XCTAssertNil(trip.latitude)
        XCTAssertNil(trip.longitude)

        let updated = try repository.updateTripCoordinates(
            tripID: trip.id, latitude: 35.45, longitude: 139.85
        )
        XCTAssertEqual(updated?.latitude, 35.45)
        XCTAssertEqual(updated?.longitude, 139.85)

        let fetched = try XCTUnwrap(repository.trip(id: trip.id))
        XCTAssertEqual(fetched.latitude, 35.45)
        XCTAssertEqual(fetched.longitude, 139.85)
        XCTAssertTrue(payloads.contains {
            if case .trip(let dto) = $0 { return dto.latitude == 35.45 && dto.longitude == 139.85 }
            return false
        }, "座標の更新は同期ペイロードとして発火する")
    }

    func testUpdateTripCoordinatesIgnoresDeletedTrip() throws {
        let context = try makeInMemoryContext()
        let repository = TripRepository(context: context)
        let trip = try repository.startTrip(kind: .boat)
        _ = try repository.deleteTrip(tripID: trip.id)
        let result = try repository.updateTripCoordinates(
            tripID: trip.id, latitude: 35.45, longitude: 139.85
        )
        XCTAssertNil(result)
        XCTAssertNil(try repository.trip(id: trip.id)?.latitude)
    }
}

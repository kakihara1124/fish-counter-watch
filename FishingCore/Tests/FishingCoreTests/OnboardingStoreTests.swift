import XCTest
@testable import FishingCore

/// 初回案内の完了フラグ（`OnboardingStore`）のテスト。
///
/// テストごとに独立した UserDefaults スイートを使い、実アプリの
/// `.standard` を汚さないようにする。
final class OnboardingStoreTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "OnboardingStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testKeyIsFixed() {
        // キー文字列を固定する（中-2 対応）。キーが変わると既存ユーザーの
        // 完了状態が黙って失われるため、変更は意図的なものだけにする。
        XCTAssertEqual(OnboardingStore.key, "onboarding.completed.v1")
    }

    func testDefaultIsNotCompleted() {
        let store = OnboardingStore(defaults: defaults)
        XCTAssertFalse(store.isCompleted, "既定は未完了")
    }

    func testMarkCompleted() {
        let store = OnboardingStore(defaults: defaults)
        store.markCompleted()
        XCTAssertTrue(store.isCompleted)
    }

    func testCompletionPersistsAcrossInstances() {
        OnboardingStore(defaults: defaults).markCompleted()
        let another = OnboardingStore(defaults: defaults)
        XCTAssertTrue(another.isCompleted, "別インスタンスでも完了が保持される")
    }

    func testResetReturnsToNotCompleted() {
        let store = OnboardingStore(defaults: defaults)
        store.markCompleted()
        XCTAssertTrue(store.isCompleted)
        store.reset()
        XCTAssertFalse(store.isCompleted, "reset で未完了に戻る")
        XCTAssertFalse(
            OnboardingStore(defaults: defaults).isCompleted,
            "reset の結果も別インスタンスから見える")
    }
}

/// 初回案内のゲート判定（`OnboardingGate`）のテスト（中-2／中-3 対応）。
final class OnboardingGateTests: XCTestCase {

    func testNewUserSeesOnboarding() {
        // 新規ユーザー（未完了・初回起動日の記録なし）→ 表示する。
        XCTAssertTrue(OnboardingGate.shouldShow(
            isCompleted: false, hasExistingFirstLaunchDate: false))
    }

    func testExistingUserDoesNotSeeOnboarding() {
        // 既存ユーザー（未完了でも初回起動日が記録済み）→ 表示しない。
        XCTAssertFalse(OnboardingGate.shouldShow(
            isCompleted: false, hasExistingFirstLaunchDate: true))
    }

    func testCompletedUserDoesNotSeeOnboarding() {
        // 完了済み → 表示しない（新規・既存どちらの扱いでも）。
        XCTAssertFalse(OnboardingGate.shouldShow(
            isCompleted: true, hasExistingFirstLaunchDate: false))
        XCTAssertFalse(OnboardingGate.shouldShow(
            isCompleted: true, hasExistingFirstLaunchDate: true))
    }
}

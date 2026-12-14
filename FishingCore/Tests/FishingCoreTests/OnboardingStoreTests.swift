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

import XCTest
@testable import Telly

/** "Pause when you lock or leave telly", and settings saved before it existed. */
final class AwayRulesTests: XCTestCase {
    func testLeavingPausesUnlessTheVideoIsInTheSmallWindow() {
        XCTAssertTrue(AwayRules.pauses(.left, setting: true, inWindow: false, castAway: false))
        XCTAssertFalse(AwayRules.pauses(.left, setting: true, inWindow: true, castAway: false))
    }

    func testLockingPausesEvenInTheSmallWindow() {
        XCTAssertTrue(AwayRules.pauses(.locked, setting: true, inWindow: false, castAway: false))
        XCTAssertTrue(AwayRules.pauses(.locked, setting: true, inWindow: true, castAway: false))
    }

    func testNothingPausesWithTheSettingOffOrOnAnotherScreen() {
        for event in [AwayRules.Event.left, .locked] {
            for inWindow in [true, false] {
                XCTAssertFalse(AwayRules.pauses(event, setting: false, inWindow: inWindow, castAway: false))
                XCTAssertFalse(AwayRules.pauses(event, setting: true, inWindow: inWindow, castAway: true))
            }
        }
    }

    func testSettingsSavedBeforeThisOneKeepWhatWasChosen() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"autoNext":false}"#.utf8))
        XCTAssertFalse(old.autoNext)
        XCTAssertTrue(old.pauseAway, "on by default")
    }

    func testSettingsComeBackAsSaved() throws {
        var chosen = Settings()
        XCTAssertTrue(chosen.pauseAway)
        chosen.pauseAway = false
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(chosen)), chosen)
    }
}

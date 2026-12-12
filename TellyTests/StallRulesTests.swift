import XCTest
@testable import Telly

/** The same cases as Fire TV's StallAdviceTest, plus a live stream the provider ends. */
final class StallRulesTests: XCTestCase {
    func testOnlyALiveChannelThatWasPlayingIsReconnectedAndNotForEver() {
        XCTAssertEqual(StallRules.action(live: true, played: true, stalledMs: 15_000, ended: false, reconnects: 0), .reconnect)
        XCTAssertEqual(StallRules.action(live: true, played: true, stalledMs: 20_000, ended: false, reconnects: 2), .reconnect)
        XCTAssertEqual(StallRules.action(live: true, played: true, stalledMs: 14_000, ended: false, reconnects: 0), .wait, "too soon")
        XCTAssertEqual(StallRules.action(live: true, played: false, stalledMs: 30_000, ended: false, reconnects: 0), .wait,
                       "still starting: the start has its own wait")
        XCTAssertEqual(StallRules.action(live: false, played: true, stalledMs: 30_000, ended: false, reconnects: 0), .wait, "films and episodes")
        XCTAssertEqual(StallRules.action(live: true, played: true, stalledMs: 30_000, ended: false, reconnects: 3), .giveUp, "tried enough")
    }

    func testALiveStreamThatEndsIsReconnectedAtOnce() {
        XCTAssertEqual(StallRules.action(live: true, played: true, stalledMs: 0, ended: true, reconnects: 0), .reconnect)
        XCTAssertEqual(StallRules.action(live: true, played: true, stalledMs: 0, ended: true, reconnects: 3), .giveUp, "tried enough")
        XCTAssertEqual(StallRules.action(live: false, played: true, stalledMs: 0, ended: true, reconnects: 0), .wait, "a film's end is its end")
        XCTAssertEqual(StallRules.action(live: true, played: false, stalledMs: 0, ended: true, reconnects: 0), .wait, "never played")
    }
}

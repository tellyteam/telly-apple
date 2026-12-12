import Foundation

/**
 * A live channel that stops: the same rule as Fire TV's StallAdvice.reconnect, since a stalled
 * stream rarely recovers on the same connection. Unit-tested.
 *
 * Here a stream can also end, when the provider closes the connection: both players report that
 * as the end, which for live TV is never true, so it's reconnected at once rather than left frozen.
 */
enum StallRules {
    /** How long a live channel that was playing stays stopped before telly reconnects it. */
    static let reconnectAfterMs: Double = 15_000
    /** Reconnections a channel gets in a row; past these, more won't help. */
    static let maxReconnects = 3
    /** Playing steadily this long, reconnections start counting afresh. */
    static let steadyMs: Double = 60_000

    enum Action { case wait, reconnect, giveUp }

    /**
     * [played]: this stream has played since it was (re)started; before that, the start has its own
     * wait. [ended]: the player says the stream ended.
     */
    static func action(live: Bool, played: Bool, stalledMs: Double, ended: Bool, reconnects: Int) -> Action {
        guard live, played, ended || stalledMs >= reconnectAfterMs else { return .wait }
        return reconnects < maxReconnects ? .reconnect : .giveUp
    }
}

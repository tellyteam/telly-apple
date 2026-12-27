import Foundation

/** What happens to a video when the device is locked, or telly is left for another app. Unit-tested. */
enum AwayRules {
    enum Event { case left, locked }

    /**
     * [setting]: "Pause when you lock or leave telly". [inWindow]: the video is in the small window,
     * so it can still be seen in another app, but not once locked. [castAway]: it's showing on
     * another screen (AirPlay), which locking doesn't hide.
     */
    static func pauses(_ event: Event, setting: Bool, inWindow: Bool, castAway: Bool) -> Bool {
        guard setting, !castAway else { return false }
        return event == .locked || !inWindow
    }
}

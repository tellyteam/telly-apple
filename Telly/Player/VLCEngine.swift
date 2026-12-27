import Foundation

/** What a VLC player is doing, in telly's terms: VLCKit 3 (Mac) and 4 (iPhone, iPad) report it differently. */
enum VLCStatus: String {
    case opening, buffering, playing, paused
    /** Played, then reached the end, or the provider closed the stream: VLC can't tell them apart. */
    case ended
    /** Stopped without ever playing: how VLC gives up on a refused stream. */
    case stopped
    case failed
}

/** Pictures and sound handled so far, for spotting stalls and for the troubleshooting log. */
struct VLCCounts {
    var decoded: Double = 0
    var shown = 0
    var lost = 0
    var audioLost = 0
    var kbits = 0
}

/** The options telly gives every VLC stream, on either version. */
enum VLCOptions {
    @MainActor static var stream: [String] { [":network-caching=1500", ":http-user-agent=\(Device.userAgent)"] }
}

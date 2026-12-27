#if os(macOS)
import AppKit
import VLCKit

/** One stream played by VLCKit 3, as on the Mac. The same shape as VLCEngineTouch's. */
@MainActor
final class VLCEngine {
    private let player = VLCMediaPlayer()
    private weak var surface: NSView?
    private var played = false

    init(url: URL, startMs: Double, surface: NSView) {
        self.surface = surface
        player.drawable = surface
        let media = VLCMedia(url: url)
        for option in VLCOptions.stream { media.addOption(option) }
        if startMs > 0 { media.addOption(":start-time=\(Int(startMs / 1000))") }
        player.media = media
        player.play()
    }

    var status: VLCStatus {
        if player.isPlaying { played = true; return .playing }
        switch player.state {
        case .error: return .failed
        case .ended: return .ended
        case .stopped: return played ? .ended : .stopped
        case .paused: return .paused
        case .buffering: return .buffering
        case .opening: return .opening
        default: return .playing
        }
    }

    var isPlaying: Bool { player.isPlaying }
    var position: Double { Double(player.time.intValue) }
    var duration: Double { Double(player.media?.length.intValue ?? 0) }
    /** VLC's clock alone isn't trusted to move on for every live stream, so frames and sound decoded count too. */
    var progressMark: Double { position + counts.decoded }

    var counts: VLCCounts {
        guard let s = player.media?.statistics else { return VLCCounts() }
        return VLCCounts(decoded: Double(s.decodedVideo) + Double(s.decodedAudio), shown: Int(s.displayedPictures),
                         lost: Int(s.lostPictures), audioLost: Int(s.lostAudioBuffers), kbits: Int(s.inputBitrate * 8000))
    }

    func play() { player.play() }
    func pause() { player.pause() }
    func seek(to ms: Double) { player.time = VLCTime(int: Int32(clamping: Int(ms))) }

    var audioTracks: [Track] { tracks(player.audioTrackIndexes, player.audioTrackNames) }
    var audioTrack: String? { "\(player.currentAudioTrackIndex)" }
    func selectAudio(_ id: String) { if let i = Int32(id) { player.currentAudioTrackIndex = i } }

    var subtitleTracks: [Track] { tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames) }
    /** nil turns them off. */
    func selectSubtitle(_ id: String?) { player.currentVideoSubTitleIndex = id.flatMap(Int32.init) ?? -1 }

    private func tracks(_ indexes: [Any]?, _ names: [Any]?) -> [Track] {
        let ids = (indexes as? [NSNumber] ?? []).map { "\($0.intValue)" }
        return zip(ids, names as? [String] ?? []).filter { $0.0 != "-1" }.map { Track(id: $0.0, name: $0.1) }
    }

    func fill(_ on: Bool) {
        let size = surface?.bounds.size ?? .zero
        player.videoCropGeometry = on && size.width > 0 && size.height > 0 ? strdup("\(Int(size.width)):\(Int(size.height))") : nil
    }

    /**
     * Stopped and freed on another thread: VLC's shutdown waits for its video output, which needs
     * the main thread to take its picture down. Done here, the two can wait on each other until the
     * system ends telly for not responding.
     */
    func stop() {
        let old = player
        DispatchQueue.global(qos: .userInitiated).async { old.stop() }
    }
}
#endif

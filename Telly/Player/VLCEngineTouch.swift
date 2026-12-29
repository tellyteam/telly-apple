#if os(iOS)
import AVKit
import os
import UIKit
@preconcurrency import VLCKit

/**
 * One stream played by VLCKit 4, as on iPhone and iPad, with picture in picture: VLC draws through
 * a system video layer, and opens the small window by itself when telly is left while playing.
 * The same shape as VLCEngineMac's.
 */
@MainActor
final class VLCEngine {
    /** One VLC for every stream, giving telly's name to the provider: VLC 4 forgets a stream's own setting when it tries again. */
    private static let library: VLCLibrary = {
        let library = VLCLibrary.shared()
        library.setHumanReadableName("telly", withHTTPUserAgent: Device.userAgent)
        return library
    }()

    private let player = VLCMediaPlayer(library: VLCEngine.library)
    private let drawing: VLCDrawing
    private let events = VLCEvents()
    /** The viewer's choice of subtitles: until there is one, they're kept off. */
    private var subtitle: String?

    /** Whether the small window is open, as it opens and closes. */
    var onPictureInPicture: ((Bool) -> Void)? {
        get { drawing.changed }
        set { drawing.changed = newValue }
    }
    /** Play (true) or pause, asked for in the small window. */
    var onWindowPlay: ((Bool) -> Void)? {
        get { drawing.asked }
        set { drawing.asked = newValue }
    }
    /** The system has hidden the small window, as it does when the device is locked. */
    var onWindowHidden: (() -> Void)? {
        get { drawing.hidden }
        set { drawing.hidden = newValue }
    }

    init(url: URL, startMs: Double, surface: UIView) {
        drawing = VLCDrawing(surface: surface, player: player)
        player.delegate = events
        player.drawable = drawing
        if let media = VLCMedia(url: url) {
            for option in VLCOptions.stream { media.addOption(option) }
            player.media = media
        }
        player.play()
        // Sought to, not given as VLC's start-time: VLC 4 then counts time from there, so the wrong
        // place would be saved, and there'd be no going back past it. VLC does it once it has opened.
        if startMs > 0 { player.time = VLCTime(number: NSNumber(value: Int64(startMs))) }
    }

    var status: VLCStatus {
        let seen = events.seen
        if seen.failed { return .failed }
        switch player.state {
        case .error: return .failed
        case .playing: return seen.buffered < 1 ? .buffering : .playing
        case .paused: return .paused
        // VLC 4 has no "ended": a stream that played stops, whether it finished or was cut off.
        case .stopping, .stopped: return seen.played ? .ended : seen.opened ? .stopped : .opening
        default: return .opening
        }
    }

    var isPlaying: Bool { player.isPlaying }
    var position: Double { max(0, player.time.value?.doubleValue ?? 0) }
    var duration: Double { max(0, player.media?.length.value?.doubleValue ?? 0) }
    /** Frames and sound decoded only: VLC 4 works its clock out between updates, so it can run on through a stall. */
    var progressMark: Double { counts.decoded }

    var counts: VLCCounts {
        guard let s = player.media?.statistics else { return VLCCounts() }
        return VLCCounts(decoded: Double(s.decodedVideo) + Double(s.decodedAudio), shown: Int(s.displayedPictures),
                         lost: Int(s.lostPictures), audioLost: Int(s.lostAudioBuffers), kbits: Int(s.inputBitrate * 8000))
    }

    /** Troubleshooting: the picture's size in dots, and the shape of each dot. */
    var shape: String {
        guard let v = player.videoTracks.first?.video else { return "unknown" }
        return "\(v.width)x\(v.height), dots \(v.sourceAspectRatio):\(v.sourceAspectRatioDenominator)"
    }

    func play() { player.play(); drawing.refresh() }
    func pause() { player.pause(); drawing.refresh() }
    func seek(to ms: Double) { player.time = VLCTime(number: NSNumber(value: Int64(ms))); drawing.refresh() }

    var audioTracks: [Track] { player.audioTracks.map { Track(id: $0.trackId, name: $0.trackName) } }
    var audioTrack: String? { player.audioTracks.first { $0.isSelected }?.trackId }
    func selectAudio(_ id: String) { player.audioTracks.first { $0.trackId == id }?.isSelectedExclusively = true }

    /** Also keeps subtitles off until chosen: a stream can add a track late, and VLC may turn it on. */
    var subtitleTracks: [Track] {
        let all = player.textTracks
        if subtitle == nil, all.contains(where: { $0.isSelected }) { player.deselectAllTextTracks() }
        return all.map { Track(id: $0.trackId, name: $0.trackName) }
    }

    /** nil turns them off. */
    func selectSubtitle(_ id: String?) {
        subtitle = id
        if let track = player.textTracks.first(where: { $0.trackId == id }) { track.isSelectedExclusively = true } else { player.deselectAllTextTracks() }
    }

    func fill(_ on: Bool) { player.videoFitMode = on ? .larger : .smaller }

    /** Opens or closes the small window from the player's own button. */
    func pictureInPicture(_ on: Bool) { on ? drawing.window?.startPictureInPicture() : drawing.window?.stopPictureInPicture() }

    /** What the small window shows (playing, paused, length) is read again. */
    func refreshWindow() { drawing.refresh() }

    /** Stopped and freed on another thread, as on the Mac: freeing it waits for VLC's own threads. */
    func stop() {
        drawing.window?.stopPictureInPicture()
        (drawing.changed, drawing.asked, drawing.hidden) = (nil, nil, nil)
        let old = player
        DispatchQueue.global(qos: .userInitiated).async { old.stop() }
    }
}

/**
 * What VLC has reported, kept from its own threads: the states telly looks at twice a second can
 * come and go between two looks (an error lasts a moment, then the player stops).
 */
private final class VLCEvents: NSObject, VLCMediaPlayerDelegate {
    struct Seen { var opened = false, played = false, failed = false; var buffered: Float = 0 }
    private let lock = OSAllocatedUnfairLock(initialState: Seen())
    var seen: Seen { lock.withLock { $0 } }

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        lock.withLock {
            switch newState {
            case .opening: $0.opened = true
            case .playing: $0.played = true
            case .error: $0.failed = true
            default: break
            }
        }
    }

    func mediaPlayerBufferingChanged(_ progress: Float) { lock.withLock { $0.buffered = progress } }
}

/** Where VLC draws, and what its picture-in-picture window asks of the player. */
private final class VLCDrawing: NSObject, VLCDrawable, VLCPictureInPictureDrawable, VLCPictureInPictureMediaControlling, @unchecked Sendable {
    private weak var surface: UIView?
    private weak var player: VLCMediaPlayer?
    /** Set by VLC on the main thread once its video is up; nil where picture in picture isn't supported. */
    private(set) var window: (any VLCPictureInPictureWindowControlling)?
    var changed: ((Bool) -> Void)?
    var asked: ((Bool) -> Void)?
    var hidden: (() -> Void)?
    private var suspension: NSKeyValueObservation?

    init(surface: UIView, player: VLCMediaPlayer) {
        self.surface = surface
        self.player = player
    }

    func refresh() { window?.invalidatePlaybackState() }

    // MARK: VLCDrawable (VLC calls these on the main thread)

    func addSubview(_ view: UIView) {
        MainActor.assumeIsolated {
            view.isUserInteractionEnabled = false
            // Follows the surface: a player opened upright turns sideways, and VLC's view would stay the upright size.
            if let surface { view.frame = surface.bounds }
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            surface?.addSubview(view)
        }
    }

    func bounds() -> CGRect { MainActor.assumeIsolated { surface?.bounds ?? .zero } }

    // MARK: VLCPictureInPictureDrawable

    func mediaController() -> any VLCPictureInPictureMediaControlling { self }

    func pictureInPictureReady() -> ((any VLCPictureInPictureWindowControlling)?) -> Void {
        { [weak self] window in
            self?.window = window
            window?.stateChangeEventHandler = { on in DispatchQueue.main.async { self?.changed?(on) } }
            self?.suspension = nil
            // VLC's controller holds the system's, which says when the window is hidden by a lock.
            guard let vlc = window as? NSObject, vlc.responds(to: Selector(("avPipController"))),
                  let system = vlc.value(forKey: "avPipController") as? AVPictureInPictureController else { return }
            self?.suspension = system.observe(\.isPictureInPictureSuspended, options: [.new]) { _, change in
                if change.newValue == true { DispatchQueue.main.async { self?.hidden?() } }
            }
        }
    }

    // MARK: VLCPictureInPictureMediaControlling

    func play() { DispatchQueue.main.async { self.asked?(true) } }
    func pause() { DispatchQueue.main.async { self.asked?(false) } }
    func seek(by offset: Int64, completion: @escaping () -> Void) {
        guard let player, player.isSeekable else { return completion() }
        _ = player.jump(withOffset: Int32(clamping: offset), completion: completion)
    }
    /** 0 is what VLC takes as live. */
    func mediaLength() -> Int64 { max(0, player?.media?.length.value?.int64Value ?? 0) }
    func mediaTime() -> Int64 { max(0, player?.time.value?.int64Value ?? 0) }
    func isMediaSeekable() -> Bool { player?.isSeekable ?? false }
    func isMediaPlaying() -> Bool { player?.isPlaying ?? false }
}
#endif

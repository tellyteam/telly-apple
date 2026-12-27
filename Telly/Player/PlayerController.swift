import AVFoundation
import AVKit
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct Track: Hashable, Identifiable {
    let id: String
    let name: String
}

/**
 * One player surface with two engines: Apple's (AVPlayer) for HLS and MP4, which it plays best and
 * most efficiently, and VLCKit for everything else (MKV, AVI, raw MPEG-TS), or whenever Apple's
 * player gives up. The UI only sees this class.
 */
@MainActor
@Observable
final class PlayerController {
    enum Engine { case apple, vlc }

    private(set) var engine: Engine = .apple
    private(set) var playing = false
    private(set) var buffering = true
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var ended = false
    private(set) var error: String?
    private(set) var audioTracks: [Track] = []
    private(set) var subtitleTracks: [Track] = []
    private(set) var audioTrack: String?
    /** nil: subtitles off (the default). */
    private(set) var subtitleTrack: String?
    /** A live channel that stopped is being opened again (StallRules). */
    private(set) var reconnecting = false
    /** The video is in the small window (picture in picture). */
    private(set) var inWindow = false
    var canUseWindow: Bool {
        #if os(iOS)
        (engine == .vlc || appleExpectsVideo) && error == nil && AVPictureInPictureController.isPictureInPictureSupported()
        #else
        false
        #endif
    }
    var fill = false { didSet { applyFill() } }
    /** "Pause when you lock or leave telly" (iPhone and iPad). */
    @ObservationIgnored var pausesAway = true {
        didSet {
            #if os(iOS)
            // Otherwise iOS pauses Apple's player itself once telly is out of sight.
            av.audiovisualBackgroundPlaybackPolicy = pausesAway ? .automatic : .continuesIfPossible
            #endif
        }
    }

    /** The view the video draws into; hosted by PlayerView. */
    let view = VideoView()

    @ObservationIgnored private let av = AVPlayer()
    @ObservationIgnored private var vlc: VLCEngine?
    #if os(iOS)
    /** Apple's small window, made with its first stream and kept for the rest. */
    @ObservationIgnored private var appleWindow: AppleWindow?
    #endif
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var allowCleartext = false
    @ObservationIgnored private var startMs: Double = 0
    @ObservationIgnored private var appleStartedAt = Date.distantPast
    @ObservationIgnored private var appleExpectsVideo = true
    @ObservationIgnored private var subtitlesSettled = false
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    /**
     * Stalls (StallRules): whether this is live TV, reconnections in a row, whether this stream has
     * played since it was (re)started, when it last moved on, since when it has moved on steadily,
     * and how far it had got at the last tick.
     */
    @ObservationIgnored private var live = false
    @ObservationIgnored private var reconnects = 0
    @ObservationIgnored private var playedThisStream = false
    @ObservationIgnored private var movedAt = Date()
    @ObservationIgnored private var steadySince: Date?
    @ObservationIgnored private var progressMark: Double = 0
    /** Meant to be playing: false once paused, so a channel that ends while paused isn't started again. */
    @ObservationIgnored private var wanted = true
    /** The channel dropped with nothing on screen to show it: opened again on coming back. */
    @ObservationIgnored private var droppedAway = false

    init() {
        av.appliesMediaSelectionCriteriaAutomatically = false
        view.playerLayer.player = av
        view.playerLayer.videoGravity = .resizeAspect
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /** Plays [urlString], starting at [startAt] ms. [live]: a live channel, reconnected if it stops. */
    func load(_ urlString: String, startAt: Double, allowCleartext: Bool, live: Bool) {
        let next = URL(string: urlString)
        let onApple = ["m3u8", "mp4", "m4v", "mov", "mp3", "aac", "m4a"].contains(next?.pathExtension.lowercased() ?? "")
        let playable = next != nil && (next?.scheme != "http" || allowCleartext)
        let keepsWindow = inWindow && engine == .apple && onApple && playable
        #if os(iOS)
        let unseen = Device.inBackground && AwayRules.pauses(.left, setting: pausesAway, inWindow: keepsWindow, castAway: castAway)
        #endif
        stopEngines(keepingWindow: keepsWindow)
        resetState()
        (self.live, reconnects, reconnecting, wanted, droppedAway) = (live, 0, false, true, false)
        guard let u = next else { error = "This stream's address isn't valid."; return }
        if u.scheme == "http" && !allowCleartext {
            error = "This stream uses plain HTTP, which is turned off. Allow it in Settings → Your provider."
            return
        }
        url = u
        self.allowCleartext = allowCleartext
        startMs = startAt
        let ext = u.pathExtension.lowercased()
        log("load .\(ext.isEmpty ? "(none)" : ext) from \(u.scheme ?? "?") start=\(Int(startAt / 1000))s")
        if Self.probing { Task { await Self.probe(u, allowCleartext: allowCleartext) } }
        #if os(iOS)
        // The next episode, with telly out of sight and no small window for it: it waits.
        if unseen {
            engine = onApple ? .apple : .vlc
            return waitToReturn("telly isn't on screen")
        }
        #endif
        if onApple { startApple() } else { startVLC() }
    }

    private func resetState() {
        (position, duration, ended, error, buffering, playing) = (0, 0, false, nil, true, false)
        (audioTracks, subtitleTracks, audioTrack, subtitleTrack, subtitlesSettled) = ([], [], nil, nil, false)
    }

    private func restartStallClock() {
        (playedThisStream, movedAt, steadySince, progressMark) = (false, Date(), nil, 0)
    }

    private func startApple() {
        guard let url else { return }
        engine = .apple
        restartStallClock()
        appleStartedAt = Date()
        appleExpectsVideo = !["mp3", "aac", "m4a"].contains(url.pathExtension.lowercased())
        log("engine: Apple")
        let item = AVPlayerItem(url: url)
        av.replaceCurrentItem(with: item)
        if startMs > 0 { av.seek(to: CMTime(value: CMTimeValue(startMs), timescale: 1000)) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended = true }
        }
        av.play()
        view.showsApple = true
        #if os(iOS)
        if appleWindow == nil {
            appleWindow = AppleWindow(layer: view.playerLayer)
            appleWindow?.changed = { [weak self] on in if self?.engine == .apple { self?.windowChanged(on) } }
            appleWindow?.hidden = { [weak self] in if Device.inBackground { self?.locked("window hidden") } }
        }
        #endif
    }

    private func startVLC() {
        guard let url else { return }
        engine = .vlc
        restartStallClock()
        log("engine: VLC")
        vlc = VLCEngine(url: url, startMs: startMs, surface: view.vlcSurface)
        #if os(iOS)
        vlc?.onPictureInPicture = { [weak self] on in self?.windowChanged(on) }
        vlc?.onWindowPlay = { [weak self] on in on ? self?.resume() : self?.pause() }
        vlc?.onWindowHidden = { [weak self] in if Device.inBackground { self?.locked("window hidden") } }
        #endif
        view.showsApple = false
        applyFill()
    }

    /** [keepingWindow]: Apple's player is about to play something else, in the small window it already has. */
    private func stopEngines(keepingWindow: Bool = false) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if keepingWindow { return }
        av.pause()
        av.replaceCurrentItem(with: nil)
        vlc?.stop()
        vlc = nil
        #if os(iOS)
        appleWindow?.close()
        #endif
        inWindow = false
    }

    func shutdown() {
        ticker?.invalidate()
        ticker = nil
        stopEngines()
    }

    // MARK: Controls

    func togglePlay() { playing ? pause() : resume() }

    func pause() {
        wanted = false
        if engine == .apple { av.pause() } else { vlc?.pause() }
        playing = false
    }

    func resume() {
        wanted = true
        if droppedAway { return reopen() }
        // A channel that ended while paused has nothing left to play: it's opened again.
        if live, error == nil, engine == .apple ? ended : vlc?.status == .ended { return reopen() }
        if engine == .apple { av.play() } else { vlc?.play() }
        playing = true
    }

    #if os(iOS)
    /** The small window, from the player's button. */
    func toggleWindow() {
        chosenWindow = !inWindow
        openWindow(!inWindow)
    }

    private func openWindow(_ on: Bool) {
        if engine == .vlc { vlc?.pictureInPicture(on) } else if on { appleWindow?.open() } else { appleWindow?.close() }
    }

    /** Back in telly: a window that opened by itself, on leaving, gives the video back to the player. */
    func returned() {
        if droppedAway { return reopen() }
        if inWindow && !chosenWindow { openWindow(false) }
    }

    /**
     * Telly is no longer on screen: left for another app, or the device was locked. The small window
     * takes a moment to open, so a video that could be in one is given that long first.
     */
    func left() {
        guard pausesAway, wanted, error == nil else { return }
        Task {
            var waits = canUseWindow ? 10 : 0
            while waits > 0, !inWindow, Device.inBackground {
                try? await Task.sleep(for: .milliseconds(100))
                waits -= 1
            }
            if Device.inBackground { away(.left) }
        }
    }

    /**
     * The device was locked, which hides the small window too. Not only when iOS counts telly as in
     * the background: with the small window open, it may not yet when it says the device is locking.
     */
    func locked(_ sign: String) {
        log("locked, by: \(sign); app state \(UIApplication.shared.applicationState.rawValue), wanted \(wanted), setting \(pausesAway), window \(inWindow)")
        away(.locked)
    }

    private var castAway: Bool { engine == .apple && av.isExternalPlaybackActive }

    private func away(_ event: AwayRules.Event) {
        guard wanted, AwayRules.pauses(event, setting: pausesAway, inWindow: inWindow, castAway: castAway) else { return }
        log("paused: \(event == .left ? "left telly" : "locked")")
        pause()
    }

    /**
     * Closed while telly isn't on screen: nothing shows the video any more, so it pauses. That's its
     * ✕, or a channel that dropped, which is opened again on coming back.
     */
    private func windowChanged(_ on: Bool) {
        inWindow = on
        if !on { chosenWindow = false }
        log("small window \(on ? "opened" : "closed")")
        guard !on, Device.inBackground, wanted else { return }
        if live && vlc?.status == .ended { waitToReturn("channel dropped") } else { pause() }
    }

    /**
     * Opened on coming back to telly, not now: with VLC next and no small window for it. VLC's window
     * closes with each stream, and iOS won't let telly open another from the background, so playing
     * now would be sound with no picture.
     */
    private func waitToReturn(_ why: String) {
        log("waiting for telly to be on screen: \(why)")
        stopEngines()
        (droppedAway, wanted, playing, buffering, reconnecting) = (true, false, false, false, false)
    }
    #endif

    func seek(to ms: Double) {
        let target = max(0, duration > 0 ? min(ms, duration - 1000) : ms)
        if engine == .apple {
            av.seek(to: CMTime(value: CMTimeValue(target), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            vlc?.seek(to: target)
        }
        position = target
        ended = false
    }

    func skip(_ seconds: Double) { seek(to: position + seconds * 1000) }

    func selectAudio(_ id: String) {
        if engine == .apple {
            Task { await selectApple(.audible, id) }
        } else {
            vlc?.selectAudio(id)
        }
        audioTrack = id
    }

    func selectSubtitle(_ id: String?) {
        if engine == .apple {
            Task { await selectApple(.legible, id) }
        } else {
            vlc?.selectSubtitle(id)
        }
        subtitleTrack = id
    }

    private func selectApple(_ c: AVMediaCharacteristic, _ id: String?) async {
        guard let item = av.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: c) else { return }
        item.select(id.flatMap { Int($0) }.flatMap { group.options.indices.contains($0) ? group.options[$0] : nil }, in: group)
    }

    private func applyFill() {
        if engine == .apple {
            view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        } else {
            vlc?.fill(fill)
        }
    }

    // MARK: State

    private func tick() {
        if engine == .apple { tickApple() } else { tickVLC() }
        watchStall()
    }

    /**
     * A live channel that had been playing and stops moving on for a while, or that its player says
     * has ended, is opened again (StallRules); past the last try, it says so, with Try again.
     */
    private func watchStall() {
        let (mark, meantToPlay, streamEnded) = engine == .apple ? appleProgress() : vlcProgress()
        let now = Date()
        let moved = mark != progressMark
        progressMark = mark
        if moved && meantToPlay {
            playedThisStream = true
            reconnecting = false
            if steadySince == nil { steadySince = now }
            if let steadySince, now.timeIntervalSince(steadySince) * 1000 >= StallRules.steadyMs { reconnects = 0 }
        } else {
            steadySince = nil
        }
        // Paused, by the viewer or by iOS for a call, isn't a stall.
        if moved || (!meantToPlay && !streamEnded) { movedAt = now }
        guard error == nil, wanted else { return }
        switch StallRules.action(live: live, played: playedThisStream, stalledMs: now.timeIntervalSince(movedAt) * 1000,
                                 ended: streamEnded, reconnects: reconnects) {
        case .wait: break
        case .reconnect: reconnect(ended: streamEnded)
        case .giveUp:
            log("live stream \(streamEnded ? "ended" : "stalled") after \(reconnects) reconnections; giving up")
            stopEngines()
            (buffering, playing, reconnecting) = (false, false, false)
            error = "This channel keeps stopping. Your connection or your provider may be slow right now: try again in a moment."
        }
    }

    /** How far Apple's player has got, whether it's trying to play (not paused), and whether the stream ended. */
    private func appleProgress() -> (Double, Bool, Bool) {
        guard av.currentItem != nil else { return (progressMark, false, false) }
        return (position, av.timeControlStatus != .paused, ended)
    }

    /** The same for VLC, by what it has decoded. It reports a stream the provider closes as ended. */
    private func vlcProgress() -> (Double, Bool, Bool) {
        guard let vlc else { return (progressMark, false, false) }
        let status = vlc.status
        return (vlc.progressMark, ![.paused, .stopped, .ended, .failed].contains(status), status == .ended)
    }

    /** The same channel again, on the same player, counting reconnections in a row. */
    private func reconnect(ended: Bool) {
        reconnects += 1
        log("live stream \(ended ? "ended" : "stalled"); reconnecting (\(reconnects) of \(StallRules.maxReconnects))")
        #if os(iOS)
        if inWindow && Device.inBackground && engine == .vlc { return waitToReturn("channel dropped") }
        #endif
        reopen()
    }

    /** Opens the channel again, or a film where it had got to, with the engine it was on. */
    private func reopen() {
        (wanted, droppedAway) = (true, false)
        startMs = live ? 0 : position > 0 ? position : startMs
        let onVLC = engine == .vlc
        stopEngines(keepingWindow: inWindow && !onVLC)
        resetState()
        reconnecting = live
        if onVLC { startVLC() } else { startApple() }
    }

    private func tickApple() {
        guard let item = av.currentItem else { return }
        if item.status == .failed {
            log("Apple failed: \(item.error.map { ($0 as NSError).domain + " " + String(($0 as NSError).code) + " " + $0.localizedDescription } ?? "no error"); trying VLC")
            // Apple's player can't open it: VLC usually can.
            return fallBackToVLC()
        }
        let d = item.duration.seconds
        duration = d.isFinite ? d * 1000 : 0
        let t = av.currentTime().seconds
        if t.isFinite { position = t * 1000 }
        playing = av.timeControlStatus == .playing || av.rate > 0
        buffering = av.timeControlStatus == .waitingToPlayAtSpecifiedRate || item.status == .unknown
        // The small window's own buttons work Apple's player directly.
        if inWindow, !ended { wanted = av.timeControlStatus != .paused }
        if item.status == .readyToPlay && audioTracks.isEmpty { Task { await loadAppleTracks(item) } }
        // Apple opened the stream and is playing sound, but shows no picture: a video codec it can't
        // display (UHD channels are usually HEVC in MPEG-TS, which AVFoundation won't render even as
        // it decodes the audio). It never flags this as a failure, so hand off to VLC, which can.
        if appleExpectsVideo, item.status == .readyToPlay, av.timeControlStatus == .playing,
           item.presentationSize == .zero, Date().timeIntervalSince(appleStartedAt) > 3 {
            log("Apple plays audio but no picture after 3s; trying VLC")
            fallBackToVLC()
        }
    }

    private func fallBackToVLC() {
        startMs = position > 0 ? position : startMs
        #if os(iOS)
        let unseen = inWindow && Device.inBackground
        #endif
        // Apple may still be playing the sound: silenced before VLC starts the same stream, or both play at once.
        stopEngines()
        #if os(iOS)
        if unseen {
            engine = .vlc
            return waitToReturn("Apple's player gave up")
        }
        #endif
        startVLC()
    }

    private func loadAppleTracks(_ item: AVPlayerItem) async {
        let asset = item.asset
        if let g = try? await asset.loadMediaSelectionGroup(for: .audible) {
            audioTracks = g.options.enumerated().map { Track(id: "\($0.offset)", name: $0.element.displayName) }
            if let selected = item.currentMediaSelection.selectedMediaOption(in: g), let i = g.options.firstIndex(of: selected) { audioTrack = "\(i)" }
        }
        if let g = try? await asset.loadMediaSelectionGroup(for: .legible) {
            subtitleTracks = g.options.enumerated().map { Track(id: "\($0.offset)", name: $0.element.displayName) }
            // Subtitles start off, even when a stream marks a track as default.
            item.select(nil, in: g)
        }
    }

    private func tickVLC() {
        guard let vlc else { return }
        let status = vlc.status
        if status != lastStatus {
            lastStatus = status
            log("VLC \(status.rawValue) playing=\(vlc.isPlaying)")
            #if os(iOS)
            if status == .playing { log("picture \(vlc.shape)") }
            vlc.refreshWindow()
            #endif
        }
        // Once stopped, VLC may no longer know these: the end keeps the last ones.
        if status != .ended { (position, duration) = (vlc.position, vlc.duration) }
        playing = vlc.isPlaying
        switch status {
        case .failed, .stopped: if error == nil { failed() }
        case .ended: (ended, buffering) = (true, false)
        case .opening, .buffering: buffering = true
        case .playing, .paused: buffering = false
        }
        if vlc.isPlaying {
            let tracks = vlc.audioTracks
            if tracks != audioTracks { audioTracks = tracks; audioTrack = vlc.audioTrack }
            let subs = vlc.subtitleTracks
            if subs != subtitleTracks { subtitleTracks = subs }
            if !subtitlesSettled {
                // Subtitles start off, even when a file marks a track as default.
                vlc.selectSubtitle(nil)
                subtitlesSettled = true
            }
            logStats(vlc)
        }
    }

    /** Troubleshooting (TELLY_PLAYER_LOG): pictures shown and lost, every 5 s. Never the address. */
    private func logStats(_ vlc: VLCEngine) {
        guard Self.logging, Date().timeIntervalSince(lastLog) >= 5 else { return }
        lastLog = Date()
        let n = vlc.counts
        let line = "player: \(Self.clock()) \(Int(position / 1000))s shown=\(n.shown) lost=\(n.lost) audio lost=\(n.audioLost) \(n.kbits) kbit/s\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    @ObservationIgnored private var lastLog = Date.distantPast
    @ObservationIgnored private var lastStatus: VLCStatus?
    /** The window was opened with the player's button, so it stays while telly is on screen. */
    @ObservationIgnored private var chosenWindow = false
    @ObservationIgnored private var explaining = false

    /** Neither engine could play it: says why, from how the provider answers for the stream. */
    private func failed() {
        guard error == nil, !explaining, let url else { return }
        explaining = true
        buffering = false
        Task {
            let status = await Self.status(of: url, allowCleartext: allowCleartext)
            explaining = false
            guard self.url == url else { return }
            error = Self.explain(status)
            log("failed: provider answered \(status.map(String.init) ?? "nothing")")
        }
    }

    /** What the provider answers for [url] (the status only), or nil if it can't be reached. */
    private static func status(of url: URL, allowCleartext: Bool) async -> Int? {
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        r.setValue("\(Device.userAgent)/1", forHTTPHeaderField: "User-Agent")
        return ((try? await URLSession.shared.data(for: r, delegate: RedirectGuard(allowCleartext: allowCleartext)))?.1 as? HTTPURLResponse)?.statusCode
    }

    static func explain(_ status: Int?) -> String {
        switch status {
        case nil: return "Couldn't reach your provider. Check your internet connection."
        case 401: return "Your provider didn't accept the login for this stream. Check it in Settings → Providers."
        case 403, 511:
            return "Your provider refused this stream. This often happens on a VPN: try turning it off. If not, the channel may be off air, or not part of your subscription."
        case 404, 410: return "This stream isn't on your provider any more. Refreshing your lists in Settings may help."
        case 458, 509: return "Your provider says the account is already in use, perhaps on another device. Stop watching there and try again."
        case 429, 503: return "Your provider is busy. Try again in a minute."
        default: return "This stream won't play. It may be off air, or in a format telly can't open."
        }
    }

    /**
     * Troubleshooting: asks for the stream as each player would, and logs only what came back
     * (status, type, the host it was redirected to, the playlist's first line). Never the address.
     */
    private static func probe(_ url: URL, allowCleartext: Bool) async {
        // The same stream in the other live format, too.
        let other = url.pathExtension == "m3u8" ? url.deletingPathExtension().appendingPathExtension("ts") : nil
        for (agent, target) in [("AppleCoreMedia/1.0.0 (Macintosh)", url), ("VLC/3.0.21 LibVLC/3.0.21", url), ("\(Device.userAgent)/1", url)]
            + (other.map { [("VLC/3.0.21 .ts", $0)] } ?? []) {
            let url = target
            var r = URLRequest(url: url, timeoutInterval: 15)
            r.setValue(agent, forHTTPHeaderField: "User-Agent")
            r.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            do {
                let (data, response) = try await URLSession.shared.data(for: r, delegate: RedirectGuard(allowCleartext: allowCleartext))
                let h = response as? HTTPURLResponse
                let moved = response.url?.host != url.host ? " redirected to \(response.url?.host ?? "?")" : ""
                let first = String(decoding: data.prefix(60), as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
                let safeFirst = first.hasPrefix("#") ? first : "(\(data.count) bytes)"
                FileHandle.standardError.write(Data("player: probe [\(agent.prefix(14))] \(h?.statusCode ?? 0) \(h?.value(forHTTPHeaderField: "Content-Type") ?? "-")\(moved) \(safeFirst)\n".utf8))
            } catch {
                FileHandle.standardError.write(Data("player: probe [\(agent.prefix(14))] failed: \((error as NSError).code) \(error.localizedDescription)\n".utf8))
            }
        }
    }

    /** Troubleshooting (TELLY_PLAYER_LOG): what the player does. Never the address (it holds the login). */
    private func log(_ line: String) {
        guard Self.logging else { return }
        FileHandle.standardError.write(Data("player: \(Self.clock()) \(line)\n".utf8))
    }
    /** The device's own time: over a cable, lines can arrive many seconds late. */
    private static func clock() -> String { Date().formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: .current)) }
    private static let logging = ProcessInfo.processInfo.environment["TELLY_PLAYER_LOG"] != nil
    /** TELLY_PLAYER_LOG=quiet leaves the probes out: they can use up a provider's only connection. */
    private static let probing = logging && ProcessInfo.processInfo.environment["TELLY_PLAYER_LOG"] != "quiet"
}

#if os(iOS)
/** Hosts both engines' output: an AVPlayerLayer, and a plain view VLC draws into. */
final class VideoView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    let vlcSurface = UIView()

    var showsApple = true {
        didSet { vlcSurface.isHidden = showsApple }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        vlcSurface.isUserInteractionEnabled = false
        vlcSurface.backgroundColor = .black
        vlcSurface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        vlcSurface.isHidden = true
        addSubview(vlcSurface)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        vlcSurface.frame = bounds
    }
}
#else
/** Hosts both engines' output: an AVPlayerLayer, and a plain view VLC draws into. */
final class VideoView: NSView {
    let playerLayer = AVPlayerLayer()
    let vlcSurface = NSView()

    var showsApple = true {
        didSet { vlcSurface.isHidden = showsApple }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
        vlcSurface.wantsLayer = true
        vlcSurface.layer?.backgroundColor = NSColor.black.cgColor
        vlcSurface.autoresizingMask = [.width, .height]
        vlcSurface.isHidden = true
        addSubview(vlcSurface)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
        vlcSurface.frame = bounds
    }

    /** Clicks and hovers go to the player's controls, not the video. */
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif

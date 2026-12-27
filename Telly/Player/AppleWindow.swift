#if os(iOS)
import AVKit

/**
 * The small window (picture in picture) for Apple's player; VLC has its own. It opens by itself when
 * telly is left while playing, and unlike VLC's it stays open from one stream to the next.
 */
@MainActor
final class AppleWindow: NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private let system: AVPictureInPictureController
    private var suspension: NSKeyValueObservation?

    /** Whether the window is open, as it opens and closes. */
    var changed: ((Bool) -> Void)?
    /** The system has hidden the window, as it does when the device is locked. */
    var hidden: (() -> Void)?

    init?(layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let system = AVPictureInPictureController(playerLayer: layer) else { return nil }
        self.system = system
        super.init()
        system.delegate = self
        system.canStartPictureInPictureAutomaticallyFromInline = true
        suspension = system.observe(\.isPictureInPictureSuspended, options: [.new]) { [weak self] _, change in
            if change.newValue == true { DispatchQueue.main.async { self?.hidden?() } }
        }
    }

    func open() { system.startPictureInPicture() }
    func close() { if system.isPictureInPictureActive { system.stopPictureInPicture() } }

    // MARK: AVPictureInPictureControllerDelegate

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) { changed?(true) }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { changed?(false) }
    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { changed?(false) }

    /** The player is still open behind the window, so there's nothing to put back first. */
    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }
}
#endif

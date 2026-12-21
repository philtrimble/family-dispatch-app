import AVFoundation
import SwiftUI
import UIKit

/// Carries a non-`Sendable` value across the hop out of a Photos callback.
///
/// `PHImageManager` answers on a queue of its own choosing and `AVPlayerItem` is not
/// `Sendable`, so strict concurrency will not let the result cross a continuation on its
/// own. Nothing touches the item between the callback and the main actor picking it up, so
/// the box is safe in the way the compiler cannot see.
struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
}

/// One video slide: an `AVPlayer` plus the looping that keeps a short clip from freezing
/// on its last frame.
///
/// A class rather than a struct because the end-of-item observer has to be torn down, and
/// tying that to the object's lifetime means a slide that is replaced stops playing and
/// unregisters without the view having to remember to do either.
@MainActor
final class SlideshowPlayer {
    let player: AVQueuePlayer
    private var looper: AVPlayerLooper?

    /// How long to let a clip buffer before giving up and playing it anyway.
    static let prepareTimeout: TimeInterval = 8
    /// Once the item reports ready, how much longer to wait for it to also say it can keep
    /// up. Some items never set that flag until playback is actually attempted, so this
    /// stops a healthy clip being held for the full timeout.
    static let keepUpGrace: TimeInterval = 2

    init(item: AVPlayerItem, muted: Bool) {
        player = AVQueuePlayer()
        player.isMuted = muted
        // Hold off starting until the clip can play through, rather than opening on an
        // empty buffer. Clips in an iCloud library are not on this Mac at all.
        player.automaticallyWaitsToMinimizeStalling = true
        // AVPlayerLooper rather than seeking to zero at each end. A seek discards the
        // buffer, so a short clip that streams would re-fetch on every lap and judder at
        // exactly the moment it should be seamless.
        looper = AVPlayerLooper(player: player, templateItem: item)
    }

    /// Wait until the clip can actually play, within reason.
    ///
    /// The slideshow loads one slide ahead, so this time is spent while the previous slide
    /// is still on screen and costs nothing visible. Returns false only if the item failed
    /// outright, so the caller can fall back to a poster frame.
    func prepare() async -> Bool {
        let deadline = Date().addingTimeInterval(Self.prepareTimeout)
        var readySince: Date?

        while Date() < deadline {
            if let item = player.currentItem {
                switch item.status {
                case .failed:
                    return false
                case .readyToPlay:
                    if item.isPlaybackLikelyToKeepUp { return true }
                    let since = readySince ?? Date()
                    readySince = since
                    if Date().timeIntervalSince(since) > Self.keepUpGrace { return true }
                default:
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // Out of time: play it anyway if it is at least ready, rather than skipping a clip
        // that is merely slow to buffer.
        return player.currentItem?.status == .readyToPlay
    }

    /// No seek here: the item has never been played, and seeking a streamed item throws
    /// away the buffer `prepare()` just waited for.
    func play() {
        player.play()
    }

    /// `isolated` so teardown runs on the main actor and may touch main-actor state, the
    /// same reason `AppleCalendarIntegration` declares its deinit that way.
    isolated deinit {
        looper?.disableLooping()
        player.pause()
        player.removeAllItems()
    }
}

/// Full-bleed video playback for a slide.
///
/// An `AVPlayerLayer` behind a plain `UIView` rather than SwiftUI's `VideoPlayer`, which
/// brings transport controls a wall display has no use for and no way to dismiss.
struct SlideshowVideoView: UIViewRepresentable {
    let player: AVPlayer
    /// `.resizeAspectFill` to match how the stills are drawn, so a clip and a photo in the
    /// same album fill the tile the same way instead of one of them letterboxing.
    var gravity: AVLayerVideoGravity = .resizeAspectFill

    final class HostView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer {
            // Safe by construction: `layerClass` above guarantees the type.
            layer as! AVPlayerLayer
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.playerLayer.videoGravity = gravity
    }
}

/// How long a slide stays on screen.
///
/// Pulled out of the view because the video case has three competing bounds — the clip's
/// own length, a floor so a one-second clip is not a flicker, and a ceiling so a long clip
/// cannot stall the board — and getting the order of those wrong is not something a kitchen
/// wall makes obvious.
public enum SlideshowHold {
    /// Shortest a clip is held, looping if it is briefer than this.
    public static let minimumVideoSeconds: TimeInterval = 4

    public static func seconds(forVideoOfLength duration: TimeInterval,
                               interval: TimeInterval,
                               maximum: TimeInterval,
                               minimum: TimeInterval = minimumVideoSeconds) -> TimeInterval {
        // A clip of unknown or nonsense length falls back to the still-photo interval
        // rather than to zero, which would spin the slideshow.
        guard duration.isFinite, duration > 0 else { return max(interval, minimum) }
        let ceiling = max(minimum, maximum)
        return min(max(duration, minimum), ceiling)
    }
}

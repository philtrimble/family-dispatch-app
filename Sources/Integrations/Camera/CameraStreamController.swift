import AVFoundation
import Combine
import CoreMedia
import SwiftUI

/// Owns one camera's live connection and the layer it renders into.
///
/// The display layer lives here rather than in the SwiftUI view on purpose. SwiftUI rebuilds
/// views freely — a layout change, a settings edit, a tile moving — and a layer owned by the
/// view would be torn down and rebuilt with it, dropping the connection and showing a black
/// rectangle until the next keyframe. Keeping it alongside the session means the picture
/// survives anything happening to the board around it.
@MainActor
public final class CameraStreamController: ObservableObject {
    public enum State: Equatable {
        case idle
        case connecting
        case playing
        case failed(String)
    }

    @Published public private(set) var state: State = .idle
    /// Set once a picture has actually been displayed, so the tile can tell "connected but
    /// waiting for a keyframe" from "showing video".
    @Published public private(set) var hasPicture = false

    public let layer = AVSampleBufferDisplayLayer()

    private let camera: CameraDefinition
    private var session: RTSPStreamSession?
    private var pump: Task<Void, Never>?
    private var formatDescription: CMFormatDescription?
    private var viewers = 0
    private var stopTimer: Task<Void, Never>?

    public init(camera: CameraDefinition) {
        self.camera = camera
        layer.videoGravity = .resizeAspect
    }

    /// Called when a tile showing this camera appears. Reference counted, so two tiles on
    /// the same camera share one connection rather than opening two — cameras commonly cap
    /// concurrent sessions at two or three, and the second tile would fail for no visible
    /// reason.
    public func retain() {
        viewers += 1
        stopTimer?.cancel()
        stopTimer = nil
        startIfNeeded()
    }

    public func release() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        // A grace period, because SwiftUI routinely removes and re-adds a view within the
        // same frame. Tearing the connection down immediately would make an ordinary
        // re-layout cost a full reconnect.
        stopTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.stopIfUnwatched()
        }
    }

    private func stopIfUnwatched() {
        guard viewers == 0 else { return }
        stop()
    }

    private func startIfNeeded() {
        guard session == nil, let url = camera.url else {
            if camera.url == nil { state = .failed("That camera's address is not a valid URL.") }
            return
        }

        let credentials = camera.credentials ?? RTSPStreamSession.embeddedCredentials(in: url)
        let session = RTSPStreamSession(url: url, credentials: credentials)
        self.session = session
        state = .connecting
        hasPicture = false

        pump = Task { [weak self] in
            await session.start()
            guard let events = await self?.session?.events else { return }
            for await event in events {
                guard !Task.isCancelled else { return }
                await self?.handle(event)
            }
        }
    }

    public func stop() {
        pump?.cancel()
        pump = nil
        let session = self.session
        self.session = nil
        Task { await session?.stop() }
        formatDescription = nil
        state = .idle
        hasPicture = false
        layer.flushAndRemoveImage()
    }

    private func handle(_ event: RTSPStreamSession.Event) {
        switch event {
        case .connecting:
            state = .connecting
            hasPicture = false

        case .formatDescription(let description):
            // A new format description means the stream's shape changed (or this is the
            // first one). The layer must be flushed or it keeps decoding against the old
            // parameter sets and produces a smeared picture.
            if formatDescription != nil { layer.flush() }
            formatDescription = description

        case .playing:
            state = .playing

        case let .accessUnit(avcc, presentationTime, isKeyframe):
            enqueue(avcc: avcc, presentationTime: presentationTime, isKeyframe: isKeyframe)

        case .failed(let message):
            state = .failed(message)
            hasPicture = false
        }
    }

    private func enqueue(avcc: Data, presentationTime: CMTime, isKeyframe: Bool) {
        guard let formatDescription else { return }

        // The layer gives up after a decode error and has to be flushed before it will
        // accept anything again. Without this a single corrupt frame freezes the tile for
        // good, which on an unattended display means a picture that is quietly hours old.
        if layer.status == .failed {
            layer.flush()
        }
        guard layer.isReadyForMoreMediaData || isKeyframe else { return }

        switch H264SampleBuffer.sampleBuffer(avcc: avcc,
                                             formatDescription: formatDescription,
                                             presentationTime: presentationTime) {
        case .success(let sample):
            layer.enqueue(sample)
            if !hasPicture {
                hasPicture = true
                state = .playing
            }
        case .failure:
            break
        }
    }

    deinit {
        // `session` is main-actor state and cannot be touched here, but the task can be
        // cancelled, which unwinds the session's own loop and closes its socket.
        pump?.cancel()
        stopTimer?.cancel()
    }
}

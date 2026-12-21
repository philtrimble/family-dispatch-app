import SwiftUI
import Combine
import UIKit
import AVFoundation
import Photos
import PhotosUI

/// Photos integration — a full-bleed slideshow of the user's photo library, mirroring the
/// DAKboard photo header. Follows the reference `DateTimeIntegration` shape:
///   1. an `ObservableObject` that owns state + a `start()` lifecycle,
///   2. a `descriptors` array mapping `WidgetKind`s to SwiftUI views,
///   3. a `makeSettingsView()` for authorization + album selection.
///
/// Provides one widget:
///   • `photos.slideshow` — cross-fading Ken Burns slideshow of a chosen album.
///
/// Requires `NSPhotoLibraryUsageDescription` in Info.plist (already set in project.yml).
@MainActor
final class PhotosIntegration: ObservableObject, Integration {
    let id = "photos"
    let displayName = "Photos"

    /// The ordered list of image assets currently driving the slideshow.
    @Published private(set) var assets: [PHAsset] = []
    /// Bumped whenever `assets` is (re)loaded so views can restart their slideshow task.
    @Published private(set) var revision = 0
    @Published private(set) var status: IntegrationStatus = .notConfigured

    private let settings: SettingsStore

    /// Focal points already worked out, keyed by asset.
    ///
    /// A point is a property of the picture, not of the tile showing it, so it is worth
    /// exactly one detection per photo for the life of the process. On a board that loops
    /// the same album forever that means Vision runs during the first pass and never
    /// again — the difference between a cost every ten seconds and a cost once.
    private var focalPoints: [String: UnitPoint] = [:]
    /// Far more than any sane album, but bounded so a library of a hundred thousand
    /// photos cannot turn the cache into the leak it exists to avoid.
    private static let focalPointCacheLimit = 20_000

    func cachedFocalPoint(for assetID: String) -> UnitPoint? { focalPoints[assetID] }

    func cacheFocalPoint(_ point: UnitPoint, for assetID: String) {
        if focalPoints.count >= Self.focalPointCacheLimit { focalPoints.removeAll() }
        focalPoints[assetID] = point
    }

    init(settings: SettingsStore) { self.settings = settings }

    // MARK: Lifecycle

    /// Stock stills for screenshot mode, read from the app's own container.
    ///
    /// Held separately from `assets` because a `PHAsset` cannot be constructed -- there is
    /// no initializer -- so a demo photograph cannot be made to look like a library one.
    /// The slideshow checks this first and leaves the PhotoKit path untouched.
    @Published private(set) var demoImages: [UIImage] = []

    func start() {
        // Returns before PhotoKit: no authorization request and no read of anyone's
        // library. Status is reported as connected so the slideshow draws the stills
        // instead of the "no access" placeholder.
        if DemoMode.isActive {
            demoImages = DemoMode.images(in: "photos")
            status = demoImages.isEmpty
                ? .error("No demo photos in \(DemoMode.assetsDirectory.path)")
                : .connected
            return
        }
        // If access was granted in a previous launch, load immediately; otherwise the
        // status reflects `.notDetermined` and the user grants access from Settings.
        loadAssets()
    }

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "photos.slideshow", displayName: "Photo Slideshow",
                             refreshPolicy: .push,
                             makeConfigView: { config in
                AnyView(PhotoSlideshowConfigView(config: config))
            }) { [weak self] config in
                AnyView(PhotoSlideshowView(integration: self, config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(PhotosSettingsView(integration: self))
    }

    // MARK: Authorization

    var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    /// Prompt for (or re-check) read access, then load the configured album.
    func requestAccess() {
        status = .connecting
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] _ in
            Task { @MainActor in self?.loadAssets() }
        }
    }

    // MARK: Album selection

    /// Persist the chosen album. Passing a `nil`/empty id clears the choice, falling back
    /// to Favorites / all photos.
    func selectAlbum(id albumID: String?, title: String?) {
        let trimmed = albumID?.trimmingCharacters(in: .whitespaces)
        if let trimmed, !trimmed.isEmpty {
            settings.setPref(self.id, "album_id", trimmed)
            settings.setPref(self.id, "album_title", title)
        } else {
            settings.setPref(self.id, "album_id", nil)
            settings.setPref(self.id, "album_title", nil)
        }
        loadAssets()
    }

    var selectedAlbumID: String? { settings.pref(id, "album_id") }
    var selectedAlbumTitle: String? { settings.pref(id, "album_title") }

    /// User-created albums (not smart albums) for the picker in Settings.
    func userAlbums() -> [AlbumInfo] {
        guard authorizationStatus == .authorized || authorizationStatus == .limited else {
            return []
        }
        var result: [AlbumInfo] = []
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: nil)
        collections.enumerateObjects { collection, _, _ in
            let count = PHAsset.fetchAssets(in: collection, options: Self.mediaOptions()).count
            guard count > 0 else { return }
            result.append(AlbumInfo(id: collection.localIdentifier,
                                    title: collection.localizedTitle ?? "Untitled",
                                    count: count))
        }
        return result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    struct AlbumInfo: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
    }

    // MARK: Asset loading

    /// Resolve the current album (chosen → Favorites → all photos) and publish its images.
    func loadAssets() {
        switch authorizationStatus {
        case .notDetermined:
            status = .notConfigured
            assets = []
            revision += 1
            return
        case .denied, .restricted:
            status = .error("Photos access denied")
            assets = []
            revision += 1
            return
        case .authorized, .limited:
            break
        @unknown default:
            status = .error("Photos access denied")
            assets = []
            revision += 1
            return
        }

        let imageOpts = Self.mediaOptions()
        var loaded: [PHAsset] = []

        // 1) Explicitly chosen album.
        if let albumID = selectedAlbumID, !albumID.isEmpty {
            let collections = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [albumID], options: nil)
            if let collection = collections.firstObject {
                loaded = fetchImages(in: collection, options: imageOpts)
            }
        }

        // 2) Fall back to the Favorites smart album.
        if loaded.isEmpty {
            let favorites = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil)
            if let collection = favorites.firstObject {
                loaded = fetchImages(in: collection, options: imageOpts)
            }
        }

        // 3) Fall back to every image in the library.
        if loaded.isEmpty {
            let all = PHAsset.fetchAssets(with: imageOpts)
            all.enumerateObjects { asset, _, _ in loaded.append(asset) }
        }

        assets = loaded
        revision += 1
        // Authorized and images resolved (even an empty library renders a tasteful
        // placeholder) — treat access as connected.
        status = .connected
    }

    /// Stills and clips, newest first.
    ///
    /// Both are fetched regardless of the tile's setting: which of them to *show* is a
    /// per-tile choice, and a `PHAsset` is a lightweight reference, so filtering at display
    /// time costs nothing and lets two slideshow tiles disagree.
    static func mediaOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue,
                                        PHAssetMediaType.video.rawValue)
        return options
    }

    private func fetchImages(in collection: PHAssetCollection,
                             options: PHFetchOptions) -> [PHAsset] {
        var out: [PHAsset] = []
        let result = PHAsset.fetchAssets(in: collection, options: options)
        result.enumerateObjects { asset, _, _ in out.append(asset) }
        return out
    }
}

// MARK: - Slideshow

private struct PhotoSlideshowView: View {
    @ObservedObject var integration: PhotosIntegration
    let config: WidgetConfig

    // Fallback keeps previews / detached callers safe, mirroring the reference pattern.
    init(integration: PhotosIntegration?, config: WidgetConfig) {
        self.integration = integration ?? PhotosIntegration(settings: SettingsStore())
        self.config = config
    }

    /// What is on screen now. A slide is either a still or a clip; the slideshow treats
    /// them the same way apart from how long it holds them and whether it starts playback.
    private enum Slide {
        case still(UIImage, focus: UnitPoint)
        case motion(SlideshowPlayer)
    }

    @State private var index = 0
    @State private var slide: Slide?
    /// The slide being faded out from. Kept opaque underneath the incoming one for the
    /// length of the crossfade, then dropped.
    @State private var outgoing: Slide?
    @State private var outgoingIndex = -1
    /// Opacity of the incoming slide, 0 to 1 across the crossfade.
    @State private var incoming: Double = 1
    private let imageManager = PHCachingImageManager()

    private var interval: TimeInterval {
        TimeInterval(config.int("interval_seconds") ?? SlideshowDefault.intervalSeconds)
    }

    /// Dimming the photo lets a floating tile sitting on top of the slideshow stay legible.
    private var imageOpacity: Double {
        min(max(config.double("image_opacity") ?? SlideshowDefault.imageOpacity, 0.1), 1)
    }

    private var shuffles: Bool {
        (config.int("shuffle") ?? (SlideshowDefault.shuffle ? 1 : 0)) != 0
    }

    private var playsVideos: Bool {
        (config.int("play_videos") ?? (SlideshowDefault.playVideos ? 1 : 0)) != 0
    }

    private var focusMode: ImageFocus.Mode { ImageFocus.Mode(config: config) }

    /// -1 favors the oldest photos, 0 an even shuffle, +1 the newest.
    private var recencyBias: Double {
        min(max(config.double("recency_bias") ?? SlideshowDefault.recencyBias, -1), 1)
    }

    private var crossfadeSeconds: Double {
        min(max(config.double("crossfade_seconds") ?? SlideshowDefault.crossfadeSeconds, 0.1), 3)
    }

    /// A long clip would otherwise hold the board for its whole length.
    private var maximumVideoSeconds: TimeInterval {
        TimeInterval(config.int("max_video_seconds") ?? SlideshowDefault.maxVideoSeconds)
    }

    /// Off by default: a kitchen board that starts playing audio by itself is a fault, not
    /// a feature, however much the clip wants to.
    private var playsSound: Bool {
        (config.int("video_sound") ?? 0) != 0
    }

    /// The assets this tile will actually show.
    private var visibleAssets: [PHAsset] {
        playsVideos ? integration.assets : integration.assets.filter { $0.mediaType == .image }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if slide == nil {
                    PhotosPlaceholder(status: integration.status)
                }

                // A real crossfade, which needs the two pictures stacked rather than both
                // fading against the backdrop. Two layers each at partial opacity over
                // black composite to t + (1 - t)^2 of a full picture, which bottoms out at
                // 0.75 halfway through -- the dip that reads as a fade through black. With
                // the outgoing slide left opaque and only the incoming one fading in over
                // it, coverage stays at 1 the whole way across.
                ZStack {
                    if let outgoing {
                        slideBody(outgoing, size: geo.size, animated: false)
                            .id(outgoingIndex)
                    }
                    if let slide {
                        slideBody(slide, size: geo.size, animated: true)
                            .id(index)
                            .opacity(incoming)
                    }
                }
                // Dimming applied to the pair, not to each: dimming them separately would
                // let the outgoing slide show through the incoming one at full crossfade
                // and pop when it is finally removed.
                .opacity(imageOpacity)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .task(id: taskKey) {
                if DemoMode.isActive {
                    await runDemoSlideshow(targetSize: geo.size)
                } else {
                    await runSlideshow(targetSize: geo.size)
                }
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func slideBody(_ slide: Slide, size: CGSize, animated: Bool) -> some View {
        switch slide {
        case let .still(image, focus):
            KenBurnsImage(image: image,
                          size: size,
                          focus: focus,
                          duration: interval + 2,
                          animated: animated)
        case .motion(let player):
            // No Ken Burns on a clip: it already moves, and panning it as well reads as
            // the board being broken.
            SlideshowVideoView(player: player.player)
                .onAppear { if animated { player.play() } }
        }
    }

    /// Restarts the slideshow when the library reloads or the media filter changes, so a
    /// tile switched to photos-only stops mid-clip instead of finishing it.
    private var taskKey: String { "\(integration.revision)-\(playsVideos)" }

    /// The same advance-and-crossfade cycle over stock stills, for screenshot mode.
    ///
    /// A separate loop rather than a branch inside `runSlideshow`: that one is built around
    /// `PHAsset` at every step -- ordering, preloading, and a hold that depends on whether
    /// the asset is a clip -- and threading a second source through it would put demo
    /// branches in the path the real board runs on every slide, for no gain. This shares
    /// `show(_:at:)`, so the crossfade on screen is the real one.
    private func runDemoSlideshow(targetSize: CGSize) async {
        let images = integration.demoImages
        guard !images.isEmpty, targetSize.width > 0, targetSize.height > 0 else {
            slide = nil
            return
        }

        index = 0
        outgoing = nil
        incoming = 1
        slide = .still(images[0],
                       focus: await ImageFocus.focalPoint(for: images[0], mode: focusMode))
        guard images.count > 1 else { return }

        var position = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            if Task.isCancelled { break }
            position = (position + 1) % images.count
            let image = images[position]
            let point = await ImageFocus.focalPoint(for: image, mode: focusMode)
            show(.still(image, focus: point), at: position)
        }
    }

    /// Loads the first slide, then advances, pre-loading each next slide before swapping so
    /// the cross-fade never shows a blank.
    ///
    /// Shuffling walks a permutation rather than picking at random each step: a random pick
    /// shows the same photo twice in quick succession and leaves others unseen for hours,
    /// where a permutation guarantees every photo once per pass. Each pass is reshuffled, so
    /// the album does not settle into one fixed order.
    private func runSlideshow(targetSize: CGSize) async {
        let assets = visibleAssets
        guard !assets.isEmpty, targetSize.width > 0, targetSize.height > 0 else {
            slide = nil
            return
        }

        func newPass(after last: Int?) -> [Int] {
            shuffles
                ? SlideshowOrder.shuffled(count: assets.count,
                                          bias: recencyBias,
                                          avoidingFirst: last)
                : SlideshowOrder.sequential(count: assets.count)
        }

        var order = newPass(after: nil)
        var position = 0

        index = order[0]
        outgoing = nil
        incoming = 1
        slide = await loadSlide(assets[order[0]], targetSize: targetSize)

        // One asset still needs the loop when it is a clip: the hold has to elapse and the
        // video has to keep looping underneath it. A single still has nothing to do.
        if assets.count == 1, case .still = slide { return }

        while !Task.isCancelled {
            let hold = holdSeconds(for: assets[order[position]])

            guard assets.count > 1 else {
                // Lone clip: nothing to advance to, just let it loop.
                try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
                continue
            }

            var nextPosition = position + 1
            var nextOrder = order
            if nextPosition >= order.count {
                nextOrder = newPass(after: order.last)
                nextPosition = 0
            }
            let next = nextOrder[nextPosition]

            // Start fetching the next slide now rather than when the current one expires.
            // A clip streamed from iCloud then buffers while something is still on screen,
            // which is the difference between it opening smoothly and opening on an empty
            // buffer at a few frames a second.
            let preload = Task { await loadSlide(assets[next], targetSize: targetSize) }

            try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            if Task.isCancelled { preload.cancel(); break }

            order = nextOrder
            position = nextPosition
            if let loaded = await preload.value {
                show(loaded, at: next)
            }
        }
    }

    /// Swap slides with a crossfade: the outgoing picture stays opaque underneath while
    /// the incoming one fades in on top, then is dropped.
    private func show(_ next: Slide, at nextIndex: Int) {
        let fade = crossfadeSeconds
        outgoing = slide
        outgoingIndex = index
        slide = next
        index = nextIndex
        incoming = 0
        withAnimation(.easeInOut(duration: fade)) { incoming = 1 }

        // Held only for the length of the fade. Dropping the outgoing slide also drops its
        // player, whose deinit stops it and tears down its looper -- otherwise a finished
        // clip would go on decoding underneath the next one.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(fade * 1_000_000_000))
            if index == nextIndex { outgoing = nil }
        }
    }

    /// How long this asset stays up: the configured interval for a still, and for a clip
    /// its own length, floored so a brief clip is not a flicker and capped so a long one
    /// cannot stall the board.
    private func holdSeconds(for asset: PHAsset) -> TimeInterval {
        guard asset.mediaType == .video else { return interval }
        return SlideshowHold.seconds(forVideoOfLength: asset.duration,
                                     interval: interval,
                                     maximum: maximumVideoSeconds)
    }

    private func loadSlide(_ asset: PHAsset, targetSize: CGSize) async -> Slide? {
        if asset.mediaType == .video {
            if let player = await loadPlayer(asset) { return .motion(player) }
            // A clip that will not load (still syncing from iCloud, say) falls back to its
            // poster frame rather than skipping the slide and leaving a gap.
            return await still(from: asset, targetSize: targetSize)
        }
        return await still(from: asset, targetSize: targetSize)
    }

    /// A still plus the point in it worth keeping. The detection happens here, inside the
    /// preload, so it is off the screen's critical path entirely.
    private func still(from asset: PHAsset, targetSize: CGSize) async -> Slide? {
        guard let image = await loadImage(asset, targetSize: targetSize) else { return nil }
        let mode = focusMode
        guard mode != .off else { return .still(image, focus: .center) }

        if let known = integration.cachedFocalPoint(for: asset.localIdentifier) {
            return .still(image, focus: known)
        }
        let focus = await ImageFocus.focalPoint(for: image, mode: mode)
        integration.cacheFocalPoint(focus, for: asset.localIdentifier)
        return .still(image, focus: focus)
    }

    private func loadPlayer(_ asset: PHAsset) async -> SlideshowPlayer? {
        let options = PHVideoRequestOptions()
        // Not .automatic: that lets Photos hand back a degraded transcode, and the whole
        // point of the slide is the clip.
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        let boxed: UncheckedBox<AVPlayerItem?> = await withCheckedContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestPlayerItem(forVideo: asset,
                                                       options: options) { item, _ in
                if resumed { return }
                resumed = true
                continuation.resume(returning: UncheckedBox(value: item))
            }
        }
        guard let item = boxed.value else { return nil }
        let player = SlideshowPlayer(item: item, muted: !playsSound)
        // Buffer before the slide goes up, not after. A clip that cannot be made ready
        // falls through to its poster frame rather than juddering on screen.
        guard await player.prepare() else { return nil }
        return player
    }

    private func loadImage(_ asset: PHAsset, targetSize: CGSize) async -> UIImage? {
        let scale = UIScreen.main.scale
        let target = CGSize(width: max(1, targetSize.width * scale),
                            height: max(1, targetSize.height * scale))

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true

        return await withCheckedContinuation { continuation in
            var resumed = false
            imageManager.requestImage(for: asset,
                                      targetSize: target,
                                      contentMode: .aspectFill,
                                      options: options) { image, _ in
                // `.highQualityFormat` delivers a single result; guard anyway so a stray
                // second callback can never double-resume the continuation.
                if resumed { return }
                resumed = true
                continuation.resume(returning: image)
            }
        }
    }
}

/// A single slide with a slow, subtle Ken Burns zoom + pan. Each instance animates once
/// from appear; the parent gives it a fresh identity per slide via `.id(index)`.
private struct KenBurnsImage: View {
    let image: UIImage
    let size: CGSize
    /// The part of the photo worth keeping, as a unit point from its top-left.
    let focus: UnitPoint
    let duration: Double
    /// False for the slide being faded out, which should hold still rather than start a
    /// second pan of its own on the way off screen.
    let animated: Bool

    @State private var animate = false

    private var aspectRatio: CGFloat {
        guard image.size.height > 0 else { return 1 }
        return image.size.width / image.size.height
    }

    var body: some View {
        let drawn = AspectGeometry.coverSize(for: aspectRatio, in: size)
        let shift = AspectGeometry.offsetCentering(focus: focus, drawn: drawn, in: size)
        // Anchor the zoom where the subject actually ended up, not at the middle of the
        // cell. A push anchored at the center walks an off-center face towards the edge
        // and eventually off it, which is the thing this is meant to stop.
        let anchor = AspectGeometry.focusAnchorInBox(focus: focus, drawn: drawn, in: size)

        Image(uiImage: image)
            .resizable()
            .frame(width: drawn.width, height: drawn.height)
            .offset(x: shift.width, y: shift.height)
            .frame(width: size.width, height: size.height)
            // 8% rather than the 14% this used to travel: the old range cropped a further
            // seventh off the frame over the slide, which is a lot to take from a photo
            // that has already been cropped once to cover the tile.
            .scaleEffect(animate ? 1.08 : 1.0, anchor: anchor)
            .clipped()
            .onAppear {
                guard animated else { return }
                withAnimation(.easeInOut(duration: duration)) { animate = true }
            }
    }
}

/// Shown when there are no images, or access is missing/denied.
private struct PhotosPlaceholder: View {
    let status: IntegrationStatus

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.system(size: 16))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .boardTile()
    }

    private var symbol: String {
        switch status {
        case .error: return "lock.slash"
        case .notConfigured: return "photo.badge.plus"
        default: return "photo.on.rectangle.angled"
        }
    }

    private var message: String {
        switch status {
        case .error(let msg): return msg
        case .notConfigured: return "Grant Photos access in Settings to start the slideshow."
        case .connecting: return "Loading photos…"
        case .connected: return "No photos found in the selected album."
        }
    }
}

// MARK: - Settings

private struct PhotosSettingsView: View {
    @ObservedObject var integration: PhotosIntegration

    @State private var albums: [PhotosIntegration.AlbumInfo] = []
    @State private var selection: String = ""   // "" == Favorites / all photos

    var body: some View {
        Form {
            Section("Access") {
                statusRow
                if integration.authorizationStatus != .authorized {
                    Button {
                        integration.requestAccess()
                        reloadAlbums()
                    } label: {
                        Label("Grant Photos Access", systemImage: "photo.badge.plus")
                    }
                }
            }

            if integration.authorizationStatus == .authorized
                || integration.authorizationStatus == .limited {
                Section("Album") {
                    Picker("Slideshow album", selection: $selection) {
                        Text("Favorites / All Photos").tag("")
                        ForEach(albums) { album in
                            Text("\(album.title) (\(album.count))").tag(album.id)
                        }
                    }
                    .onChange(of: selection) { _, newValue in
                        let title = albums.first { $0.id == newValue }?.title
                        integration.selectAlbum(id: newValue.isEmpty ? nil : newValue,
                                                title: title)
                    }

                    Button {
                        reloadAlbums()
                    } label: {
                        Label("Refresh Albums", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
        .onAppear {
            selection = integration.selectedAlbumID ?? ""
            reloadAlbums()
        }
    }

    private var statusRow: some View {
        HStack {
            switch integration.status {
            case .connected:
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .connecting:
                Label("Loading…", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
            case .notConfigured:
                Label("Not authorized", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            case .error(let msg):
                Label(msg, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    private func reloadAlbums() {
        albums = integration.userAlbums()
        // If the stored album vanished, reset selection to the default.
        if !selection.isEmpty, !albums.contains(where: { $0.id == selection }) {
            selection = ""
        }
    }
}

/// Per-tile configuration for `photos.slideshow`: how long each photo is held.
///
/// Which album is shown is an integration-wide choice and stays in Settings, alongside the
/// photo-library permission prompt.
struct PhotoSlideshowConfigView: View {
    @Binding var config: WidgetConfig

    private var seconds: Int { config.int("interval_seconds") ?? SlideshowDefault.intervalSeconds }
    private var imageOpacity: Double { config.double("image_opacity") ?? SlideshowDefault.imageOpacity }
    private var shuffles: Bool { (config.int("shuffle") ?? (SlideshowDefault.shuffle ? 1 : 0)) != 0 }
    private var playsVideos: Bool { (config.int("play_videos") ?? (SlideshowDefault.playVideos ? 1 : 0)) != 0 }
    private var maxVideoSeconds: Int { config.int("max_video_seconds") ?? SlideshowDefault.maxVideoSeconds }
    private var playsSound: Bool { (config.int("video_sound") ?? 0) != 0 }
    private var focusMode: ImageFocus.Mode { ImageFocus.Mode(config: config) }
    private var crossfade: Double { config.double("crossfade_seconds") ?? SlideshowDefault.crossfadeSeconds }
    private var recencyBias: Double { config.double("recency_bias") ?? SlideshowDefault.recencyBias }

    var body: some View {
        Form {
            Section {
                Stepper(value: Binding(
                    get: { seconds },
                    set: { config["interval_seconds"] = String($0) }
                ), in: 5...600, step: 5) {
                    LabeledContent("Change photo every", value: Self.durationText(seconds))
                }

                Toggle("Shuffle", isOn: Binding(
                    get: { shuffles },
                    set: { config["shuffle"] = $0 ? "1" : "0" }
                ))

                if shuffles {
                    LabeledContent("Favor") {
                        HStack(spacing: 10) {
                            Text("Older").font(.system(size: 11)).foregroundStyle(.secondary)
                            Slider(value: Binding(
                                get: { recencyBias },
                                set: { config["recency_bias"] = String(format: "%.2f", $0) }
                            ), in: -1...1, step: 0.05)
                            Text("Newer").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(Self.biasText(recencyBias))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 64, alignment: .trailing)
                        }
                    }
                }

                LabeledContent("Crossfade") {
                    HStack(spacing: 10) {
                        Slider(value: Binding(
                            get: { crossfade },
                            set: { config["crossfade_seconds"] = String(format: "%.2f", $0) }
                        ), in: 0.1...3, step: 0.1)
                        Text(String(format: "%.1fs", crossfade))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .trailing)
                    }
                }
            } header: {
                Text("Timing")
            } footer: {
                Text("The Ken Burns pan runs for the whole interval, so longer holds pan more slowly. Shuffle plays the album in a random order that still shows every photo once before any repeats, reshuffling each time it reaches the end. Off, photos run newest first.\n\nFavor leans that shuffle towards one end of the album without ever excluding the other: at the extremes the favored end is roughly fifty times likelier to come up early in a pass, but every photo is still shown once before any repeats. It weights by an item's position in the album rather than its date, so a year you took a thousand photos in does not drown out the rest.")
            }

            Section {
                Toggle("Play video clips", isOn: Binding(
                    get: { playsVideos },
                    set: { config["play_videos"] = $0 ? "1" : "0" }
                ))

                if playsVideos {
                    Stepper(value: Binding(
                        get: { maxVideoSeconds },
                        set: { config["max_video_seconds"] = String($0) }
                    ), in: 5...300, step: 5) {
                        LabeledContent("Longest clip", value: Self.durationText(maxVideoSeconds))
                    }

                    Toggle("Play clip audio", isOn: Binding(
                        get: { playsSound },
                        set: { config["video_sound"] = $0 ? "1" : "0" }
                    ))
                }
            } header: {
                Text("Video")
            } footer: {
                Text("Clips in the album play in place, held for their own length rather than the photo interval — looped if they are shorter than a few seconds, cut off at the limit above if they are longer. Audio is off by default; a board that starts making noise on its own is rarely wanted.")
            }

            Section {
                Picker("Framing", selection: Binding(
                    get: { focusMode },
                    set: { config["focus_mode"] = $0.rawValue }
                )) {
                    ForEach(ImageFocus.Mode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                LabeledContent("Photo opacity") {
                    HStack(spacing: 10) {
                        Slider(value: Binding(
                            get: { imageOpacity },
                            set: { config["image_opacity"] = String(format: "%.2f", $0) }
                        ), in: 0.1...1, step: 0.05)
                        Text("\(Int(imageOpacity * 100))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .trailing)
                    }
                }
            } header: {
                Text("Photos")
            } footer: {
                Text("A photo wider or taller than the tile has to be cropped to fill it, and left to itself that crop is taken from the middle — which is where a face at the edge of a group shot gets cut. Keep faces in frame checks each photo for faces and positions the crop to hold them, anchoring the slow zoom there so it cannot drift back out. It runs on this Mac while the previous photo is still up, so it costs nothing visible, and the answer is remembered per photo so it runs once rather than on every pass.\n\nFaces and scenes additionally asks Apple's attention model where to look in photos that have no faces — landscapes, pets. Measured on this board, that second model costs around 265MB of memory for as long as the app runs, against about 48MB for faces alone, so it is off unless you want it.\n\nDimming the photos lets the tiles on top of them stay readable — useful when the slideshow sits under a floating tile.")
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Photo Slideshow")
    }

    /// Words rather than a number: "+0.65" says nothing, and the midpoint deserves a name.
    private static func biasText(_ bias: Double) -> String {
        switch bias {
        case ..<(-0.66): return "oldest"
        case ..<(-0.15): return "older"
        case ...0.15: return "even mix"
        case ...0.66: return "newer"
        default: return "newest"
        }
    }

    /// Minutes past 60s: "300s" is harder to judge at a glance than "5m".
    private static func durationText(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "\(seconds)s" }
        let minutes = Double(seconds) / 60
        return minutes == minutes.rounded()
            ? "\(Int(minutes))m"
            : String(format: "%.1fm", minutes)
    }
}

/// Defaults for a slideshow tile's config, shared by the renderer and its editor.
enum SlideshowDefault {
    static let intervalSeconds: Int = 30
    static let imageOpacity: Double = 1
    /// Off, so an existing board keeps the newest-first order it had rather than
    /// changing behavior under the user on upgrade.
    static let shuffle = false
    /// On: an album with clips in it is one the user put clips in deliberately, and a
    /// slideshow that silently skips them looks broken rather than conservative.
    static let playVideos = true
    static let maxVideoSeconds: Int = 30
    /// Faces: the failure people notice, from the model that costs 48MB rather than the
    /// one that costs 265MB.
    static let focusMode = ImageFocus.Mode.faces
    /// Shorter than the 1.2s this used to take. A long dissolve was covering for the dip
    /// through black; with a real crossfade there is nothing to hide and the slower it is
    /// the more it draws attention to itself.
    static let crossfadeSeconds: Double = 0.6
    /// An even mix, so shuffle behaves as it did until someone moves the slider.
    static let recencyBias: Double = 0
}

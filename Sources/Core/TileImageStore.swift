import UIKit

/// Stores images a user attaches to a tile (currently the photo in the middle of a gauge).
///
/// The image is *copied* into the app's container and the tile config keeps only the
/// filename. Two alternatives were rejected:
///
///   - Base64 in `WidgetConfig`. It is a `[String: String]`, so it would technically fit,
///     but every layout save would rewrite a megabyte of JSON and the settings file would
///     stop being human-readable.
///   - A bookmark to the original file. The picked file may live on a volume that isn't
///     always mounted, or the user may move it; a wall display that silently loses the
///     dog's photo months later is worse than spending a few hundred KB.
///
/// Decoded images are cached in memory because the board re-renders on every push update
/// from Home Assistant, and re-reading from disk each time would be wasteful.
@MainActor
public final class TileImageStore {
    public static let shared = TileImageStore()

    private var cache: [String: UIImage] = [:]
    private let directory: URL

    public init() {
        directory = AppDirectories.support.appendingPathComponent("TileImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func url(for name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    public func image(named name: String) -> UIImage? {
        guard !name.isEmpty else { return nil }
        if let cached = cache[name] { return cached }
        guard let image = UIImage(contentsOfFile: url(for: name).path) else { return nil }
        cache[name] = image
        return image
    }

    /// Copy image data in and return the generated filename to store in the tile config.
    ///
    /// Re-encoded as PNG rather than stored verbatim: the source could be a HEIC, a 40MP
    /// original, or something with an orientation flag, and normalizing once here keeps
    /// the render path simple. Downscaled first — this renders at a couple of hundred
    /// points inside a gauge, so a full-resolution copy is pure waste.
    @discardableResult
    public func store(data: Data) throws -> String {
        guard let source = UIImage(data: data) else { throw TileImageError.unreadable }
        let normalized = Self.downscaled(source, maxDimension: 512)
        guard let png = normalized.pngData() else { throw TileImageError.unreadable }

        let name = "\(UUID().uuidString).png"
        try png.write(to: url(for: name), options: .atomic)
        cache[name] = normalized
        return name
    }

    public func remove(named name: String) {
        guard !name.isEmpty else { return }
        cache[name] = nil
        try? FileManager.default.removeItem(at: url(for: name))
    }

    private static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

public enum TileImageError: LocalizedError {
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .unreadable: return "That file could not be read as an image."
        }
    }
}

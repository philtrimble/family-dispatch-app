import UIKit
import UniformTypeIdentifiers

/// Presents the system file picker for an image and hands back the bytes.
///
/// Deliberately imperative rather than SwiftUI's `.fileImporter`. That modifier drives
/// presentation from `@State`, and a tile's config view is rebuilt through an `AnyView`
/// (whose identity SwiftUI cannot match) every time its integration publishes — for Home
/// Assistant, on every websocket push. The rebuild resets the presentation state
/// mid-flight and the completion is never delivered: the panel appears, the user picks a
/// file, and nothing happens. Presenting straight from UIKit is immune to that.
///
/// Opens with `asCopy: true`, so the system hands back a URL inside the app's own temp
/// directory. That removes the security-scoped-resource dance entirely — the copy is
/// readable without it.
@MainActor
public final class ImageFilePicker: NSObject, UIDocumentPickerDelegate {
    /// Held for the lifetime of the presentation: `UIDocumentPickerViewController` does
    /// not retain its delegate, and without this the picker would deallocate immediately.
    private static var active: ImageFilePicker?

    private let completion: (Result<Data, Error>) -> Void

    private init(completion: @escaping (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    /// Present the picker. `completion` is called on the main actor with the file's bytes,
    /// or an error. Cancelling calls nothing — there is no failure to report.
    public static func presentImagePicker(completion: @escaping (Result<Data, Error>) -> Void) {
        guard let presenter = topViewController() else {
            completion(.failure(ImageFilePickerError.noPresenter))
            return
        }
        let delegate = ImageFilePicker(completion: completion)
        active = delegate

        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.image],
                                                        asCopy: true)
        controller.delegate = delegate
        controller.allowsMultipleSelection = false
        presenter.present(controller, animated: true)
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController,
                               didPickDocumentsAt urls: [URL]) {
        defer { Self.active = nil }
        guard let url = urls.first else {
            completion(.failure(ImageFilePickerError.noSelection))
            return
        }
        do {
            completion(.success(try Data(contentsOf: url)))
        } catch {
            completion(.failure(error))
        }
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.active = nil
    }

    /// The frontmost presented controller, so the picker isn't presented on something
    /// already covered by the layout editor's sheet.
    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        var top = windows.first(where: \.isKeyWindow)?.rootViewController
            ?? windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

public enum ImageFilePickerError: LocalizedError {
    case noPresenter
    case noSelection

    public var errorDescription: String? {
        switch self {
        case .noPresenter: return "Could not open the file picker."
        case .noSelection: return "No file was selected."
        }
    }
}

import Foundation
#if canImport(ServiceManagement)
import ServiceManagement
#endif

/// Registers the app to open when the Mac starts up.
///
/// The single most useful thing for an unattended display: after a power cut the board comes
/// back by itself instead of waiting for somebody to notice a dark screen and go and click
/// something.
///
/// `SMAppService` is the supported, sandbox-safe way to do this, it needs no helper bundle
/// and no private API, and — contrary to what this project previously assumed — it *is*
/// available to Mac Catalyst apps. The alternative that was planned, an AppKit glue bundle,
/// is unnecessary.
///
/// The registration is per user and per copy of the app, keyed by its path and signature.
/// Moving `DayBoard.app` to a different folder therefore breaks it, which is why the deploy
/// script always installs to the same place.
@MainActor
public final class StartupController: ObservableObject {
    public enum Availability: Equatable {
        case enabled
        case disabled
        /// macOS is holding the request for the user to approve in System Settings.
        case awaitingApproval
        case unsupported(String)
    }

    @Published public private(set) var availability: Availability = .disabled

    public init() {
        refresh()
    }

    public func refresh() {
        #if canImport(ServiceManagement)
        if #available(macCatalyst 16.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled:
                availability = .enabled
            case .requiresApproval:
                availability = .awaitingApproval
            case .notRegistered, .notFound:
                availability = .disabled
            @unknown default:
                availability = .disabled
            }
            return
        }
        availability = .unsupported("Opening at startup needs macOS 13 or later.")
        #else
        availability = .unsupported("Opening at startup is not available in this build.")
        #endif
    }

    /// Returns the message to show on failure, or nil on success.
    @discardableResult
    public func setEnabled(_ enabled: Bool) -> String? {
        #if canImport(ServiceManagement)
        if #available(macCatalyst 16.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                refresh()
                return nil
            } catch {
                refresh()
                // The common failure is the user having switched it off under Login Items,
                // which macOS then refuses to override — so say where to look rather than
                // leaving a toggle that silently springs back.
                return """
                       macOS would not change that (\(error.localizedDescription)). \
                       Check System Settings > General > Login Items & Extensions.
                       """
            }
        }
        return "Opening at startup needs macOS 13 or later."
        #else
        return "Opening at startup is not available in this build."
        #endif
    }
}

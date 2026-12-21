import Combine
import Foundation
import SwiftUI

/// Shows a value pulled from any HTTP endpoint — DAKboard's "External Data/JSON" block.
///
/// This is the general-purpose escape hatch: anything with a URL and a JSON (or plain text)
/// response can appear on the board without needing an integration written for it. The
/// existing Home Assistant integration covers HA properly, with a live socket; this covers
/// everything else, at the cost of polling.
@MainActor
final class FetchIntegration: ObservableObject, Integration {
    let id = "fetch"
    let displayName = "External Data"

    /// One cache entry per distinct request, so several tiles reading different fields of
    /// the same endpoint make one request between them rather than one each.
    private struct CacheEntry {
        var value: Result<Any, Error>
        var fetched: Date
    }

    @Published private var cache: [String: CacheEntry] = [:]
    private var inFlight: Set<String> = []

    init(settings: SettingsStore) {}

    var status: IntegrationStatus { .connected }
    func start() {}

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "fetch.value",
                             displayName: "External Data",
                             refreshPolicy: .push,
                             makeConfigView: { config in
                AnyView(FetchConfigView(config: config))
            }) { [weak self] config in
                AnyView(FetchValueView(integration: self, config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(FetchSettingsView())
    }

    // MARK: Fetching

    enum FetchError: LocalizedError {
        case badURL
        case http(Int)
        case notJSON

        var errorDescription: String? {
            switch self {
            case .badURL: return "That address is not a valid URL."
            case let .http(code): return "The server answered \(code)."
            case .notJSON: return "The response was not JSON."
            }
        }
    }

    func cachedValue(for urlString: String) -> Result<Any, Error>? {
        cache[urlString]?.value
    }

    /// Refreshes if the cached copy is older than `interval`. Called from the view's
    /// `task`, so a tile that is not on screen costs nothing.
    func refreshIfStale(urlString: String, interval: TimeInterval) async {
        if let entry = cache[urlString], Date().timeIntervalSince(entry.fetched) < interval {
            return
        }
        guard !inFlight.contains(urlString) else { return }
        inFlight.insert(urlString)
        defer { inFlight.remove(urlString) }

        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil else {
            cache[urlString] = CacheEntry(value: .failure(FetchError.badURL), fetched: Date())
            return
        }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            // The board is a cache of its own; a stale 304 would show yesterday's number.
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)

            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                cache[urlString] = CacheEntry(value: .failure(FetchError.http(http.statusCode)),
                                              fetched: Date())
                return
            }

            if let json = try? JSONSerialization.jsonObject(with: data,
                                                            options: [.fragmentsAllowed]) {
                cache[urlString] = CacheEntry(value: .success(json), fetched: Date())
            } else if let text = String(data: data, encoding: .utf8) {
                // Plain text is a legitimate answer: plenty of small endpoints return a
                // bare number with no JSON wrapper at all.
                cache[urlString] = CacheEntry(value: .success(text), fetched: Date())
            } else {
                cache[urlString] = CacheEntry(value: .failure(FetchError.notJSON), fetched: Date())
            }
        } catch {
            cache[urlString] = CacheEntry(value: .failure(error), fetched: Date())
        }
    }
}

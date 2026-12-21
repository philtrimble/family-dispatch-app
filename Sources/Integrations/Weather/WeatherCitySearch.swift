import Foundation
import CoreLocation

/// A place the user can pick, flattened out of a `CLPlacemark`.
struct CityMatch: Identifiable, Equatable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double

    /// Derived rather than random, so the same place found twice is the same row.
    var id: String { "\(name)|\(latitudeText),\(longitudeText)" }

    /// Four decimal places is roughly 11 metres — far finer than weather needs, and short
    /// enough to read back on a settings screen.
    var latitudeText: String { String(format: "%.4f", latitude) }
    var longitudeText: String { String(format: "%.4f", longitude) }
    var coordinateLabel: String { "\(latitudeText), \(longitudeText)" }

    static func matches(from placemarks: [CLPlacemark]) -> [CityMatch] {
        var seen: Set<String> = []
        var out: [CityMatch] = []
        for placemark in placemarks {
            guard let location = placemark.location else { continue }
            let name = CityLabel.describe(locality: placemark.locality,
                                          subAdministrativeArea: placemark.subAdministrativeArea,
                                          administrativeArea: placemark.administrativeArea,
                                          country: placemark.country)
            guard !name.isEmpty else { continue }
            let match = CityMatch(name: name,
                                  latitude: location.coordinate.latitude,
                                  longitude: location.coordinate.longitude)
            // The geocoder can return the same place more than once for a loose query.
            guard seen.insert(match.id).inserted else { continue }
            out.append(match)
        }
        return out
    }
}

/// Turning a placemark's scattered fields into one line someone can recognise.
///
/// Separate from the geocoder so the rules can be tested without a network: which fields
/// are preferred, and what happens when they are missing or repeat each other.
enum CityLabel {
    static func describe(locality: String?,
                         subAdministrativeArea: String?,
                         administrativeArea: String?,
                         country: String?) -> String {
        // Locality is the city proper. `subAdministrativeArea` (the county) stands in only
        // when there is no city, which is how unincorporated places come back.
        let place = [locality, subAdministrativeArea]
            .compactMap(Self.cleaned)
            .first
        let parts = [place, Self.cleaned(administrativeArea), Self.cleaned(country)]
            .compactMap { $0 }

        // A place whose city and state carry the same name ("New York, New York") reads as
        // a mistake, so collapse repeats while keeping the original order.
        var seen: Set<String> = []
        return parts
            .filter { seen.insert($0.lowercased()).inserted }
            .joined(separator: ", ")
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// What counts as worth sending to the geocoder.
enum CityQuery {
    /// Shortest query worth a network round trip. One character matches most of the world.
    static let minimumLength = 2

    static func isSearchable(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).count >= minimumLength
    }
}

/// Looks up places by name, so the board can be pointed at a city without the Mac having
/// to work out where it is.
///
/// Geocoding needs the network but not location permission, which makes this the reliable
/// way to set a fixed board's position — no GPS, no Wi-Fi scanning, nothing to grant.
@MainActor
final class WeatherCitySearch: ObservableObject {
    @Published private(set) var results: [CityMatch] = []
    @Published private(set) var isSearching = false
    /// Why there are no results, when that needs saying.
    @Published private(set) var message: String?

    private let geocoder = CLGeocoder()

    /// `CLGeocoder` is network-backed and carries no timeout of its own — the same shape of
    /// problem that left the weather tile loading forever, so it is bounded here too.
    private static let timeout: TimeInterval = 15

    func clear() {
        geocoder.cancelGeocode()
        results = []
        message = nil
        isSearching = false
    }

    func search(_ rawQuery: String) async {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CityQuery.isSearchable(query) else {
            clear()
            return
        }

        // Only one geocode may be in flight per geocoder.
        geocoder.cancelGeocode()
        isSearching = true
        message = nil
        defer { isSearching = false }

        let watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.geocoder.cancelGeocode()
        }
        defer { watchdog.cancel() }

        do {
            let placemarks = try await geocoder.geocodeAddressString(query)
            results = CityMatch.matches(from: placemarks)
            if results.isEmpty {
                message = "Nothing found for \u{201C}\(query)\u{201D}."
            }
        } catch {
            results = []
            message = Self.describe(error, query: query)
        }
    }

    private static func describe(_ error: Error, query: String) -> String {
        let ns = error as NSError
        guard ns.domain == kCLErrorDomain, let code = CLError.Code(rawValue: ns.code) else {
            return ns.localizedDescription
        }
        switch code {
        case .geocodeFoundNoResult, .geocodeFoundPartialResult:
            return "Nothing found for \u{201C}\(query)\u{201D}."
        case .geocodeCanceled:
            // Either a newer search replaced this one or the watchdog fired; neither is
            // worth shouting about, but a silent empty list would look like "no such city".
            return "Search timed out. Try again, or enter coordinates by hand."
        case .network:
            return "No network connection."
        default:
            return ns.localizedDescription
        }
    }
}

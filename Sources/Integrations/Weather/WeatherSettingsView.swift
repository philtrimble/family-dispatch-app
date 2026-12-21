import SwiftUI
import CoreLocation

/// Settings for the Weather integration: choose current-vs-manual location, enter manual
/// coordinates, request location permission, and a note that WeatherKit must be enabled on
/// the App ID.
struct WeatherSettingsView: View {
    @ObservedObject var integration: WeatherIntegration

    @State private var latitude: String = ""
    @State private var longitude: String = ""
    @State private var cityQuery: String = ""
    @StateObject private var citySearch = WeatherCitySearch()

    var body: some View {
        Form {
            Section("Location") {
                Picker("Source", selection: modeBinding) {
                    ForEach(WeatherIntegration.LocationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if integration.locationMode == .current {
                    LabeledContent("Permission", value: authorizationLabel)
                    if integration.authorizationStatus == .notDetermined
                        || integration.authorizationStatus == .denied
                        || integration.authorizationStatus == .restricted {
                        Button("Use current location") {
                            integration.requestLocationPermission()
                        }
                    }
                } else {
                    TextField("Latitude", text: $latitude)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("Longitude", text: $longitude)
                        .keyboardType(.numbersAndPunctuation)
                    Button("Save coordinates") {
                        integration.applyManualCoordinates(latitude: latitude, longitude: longitude)
                    }
                    // The same rule the fetch applies, so the button cannot offer to save
                    // a coordinate that would be rejected on use.
                    .disabled(WeatherCoordinates.parse(latitude: latitude,
                                                       longitude: longitude) == nil)
                }
            }

            // Offered whichever source is selected: searching for a city is a statement
            // about where the board is, so picking one switches to manual coordinates.
            // Geocoding needs the network but no location permission, which makes this the
            // dependable way to place a Mac that cannot work out where it is.
            Section("Find a city") {
                HStack {
                    TextField("City, state, or ZIP", text: $cityQuery)
                        .onSubmit { runSearch() }
                    if citySearch.isSearching {
                        ProgressView().controlSize(.small)
                    }
                    Button("Search", action: runSearch)
                        .disabled(!CityQuery.isSearchable(cityQuery) || citySearch.isSearching)
                }

                if let message = citySearch.message {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                ForEach(citySearch.results) { match in
                    Button {
                        integration.applyCity(match)
                        // Keep the hand-entry fields in step, so the chosen place is visible
                        // as coordinates rather than only as a highlighted row.
                        latitude = match.latitudeText
                        longitude = match.longitudeText
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(match.name)
                            Text(match.coordinateLabel)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Status") {
                StatusBadge(status: integration.status)
                if let updated = integration.lastUpdated {
                    LabeledContent("Last updated",
                                   value: updated.formatted(date: .omitted, time: .shortened))
                }
                Button("Refresh now") { integration.refresh() }
            }

            Section {
                Text("Weather data is provided by Apple WeatherKit. The Apple Weather "
                     + "attribution shown on the tile is required by Apple's terms.")
                Text("WeatherKit must be enabled for this App ID in the Apple Developer "
                     + "portal. The com.apple.developer.weatherkit entitlement is already "
                     + "included in the app.")
            } header: {
                Text("About")
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
        .onAppear {
            latitude = integration.manualLatitude
            longitude = integration.manualLongitude
        }
    }

    private func runSearch() {
        Task { await citySearch.search(cityQuery) }
    }

    private var modeBinding: Binding<WeatherIntegration.LocationMode> {
        Binding(
            get: { integration.locationMode },
            set: { integration.setLocationMode($0) }
        )
    }

    private var authorizationLabel: String {
        switch integration.authorizationStatus {
        case .notDetermined: return "Not requested"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .authorizedWhenInUse: return "Allowed (when in use)"
        case .authorizedAlways: return "Allowed (always)"
        @unknown default: return "Unknown"
        }
    }
}

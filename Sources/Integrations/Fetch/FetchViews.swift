import SwiftUI

/// `fetch.value` — a label and a value read from an HTTP endpoint.
struct FetchValueView: View {
    @Environment(\.tileAppearance) private var appearance
    @ObservedObject var integration: FetchIntegration
    private let config: WidgetConfig

    init(integration: FetchIntegration?, config: WidgetConfig) {
        self.integration = integration ?? FetchIntegration(settings: SettingsStore())
        self.config = config
    }

    private var urlString: String { config.string("url") }
    private var path: String { config.string("path") }
    private var label: String { config.string("label") }
    private var prefix: String { config.string("prefix") }
    private var suffix: String { config.string("suffix") }
    private var decimals: Int? { config.int("decimals") }
    private var interval: TimeInterval {
        // Floored at 10s: this polls a server somebody else runs, and a tile set to 1s would
        // be indistinguishable from a denial-of-service from their side.
        max(10, Double(config.int("interval") ?? 300))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !label.isEmpty {
                Text(label)
                    .font(appearance.font(13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            valueText
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .boardTile(label.isEmpty ? "Data" : label)
        .task(id: urlString) {
            // A loop rather than a timer so it stops by itself when the tile goes away.
            while !Task.isCancelled {
                await integration.refreshIfStale(urlString: urlString, interval: interval)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    @ViewBuilder
    private var valueText: some View {
        switch integration.cachedValue(for: urlString) {
        case .none:
            Text("…")
                .font(appearance.font(28, weight: .semibold))
                .foregroundStyle(.secondary)

        case .success(let json):
            let selected = JSONValueSelector.value(in: json, at: path)
            if let display = JSONValueSelector.display(selected, decimals: decimals) {
                Text(prefix + display + suffix)
                    .font(appearance.font(28, weight: .semibold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.4)
                    .lineLimit(1)
            } else {
                // Naming the path is the difference between a fixable mistake and a mystery:
                // the usual cause is a typo or an API that changed shape.
                message("Nothing at \"\(path.isEmpty ? "(root)" : path)\"")
            }

        case .failure(let error):
            message((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(appearance.font(13))
            .foregroundStyle(.orange)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FetchConfigView: View {
    @Binding var config: WidgetConfig

    private var interval: Int { config.int("interval") ?? 300 }

    var body: some View {
        Form {
            Section {
                TextField("https://example.com/api/thing.json", text: binding("url"))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Path, e.g. main.temp", text: binding("path"))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Source")
            } footer: {
                Text("""
                     The path walks into the JSON: main.temp, results[0].name, or blank for \
                     a response that is just a number. Anything needing a password or a \
                     token is better added as a proper integration — this sends no headers.
                     """)
            }

            Section("Display") {
                TextField("Label", text: binding("label"))
                TextField("Prefix", text: binding("prefix"))
                TextField("Suffix", text: binding("suffix"))
                Picker("Decimals", selection: Binding(
                    get: { config.int("decimals") ?? -1 },
                    set: { config["decimals"] = $0 < 0 ? "" : String($0) }
                )) {
                    Text("As received").tag(-1)
                    ForEach(0...3, id: \.self) { Text("\($0)").tag($0) }
                }
            }

            Section {
                Picker("Refresh", selection: Binding(
                    get: { interval },
                    set: { config["interval"] = String($0) }
                )) {
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                    Text("1 hour").tag(3600)
                }
            } footer: {
                Text("Tiles sharing an address share one request, so several readings from the same endpoint cost no more than one.")
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("External Data")
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { config.string(key) }, set: { config[key] = $0 })
    }
}

struct FetchSettingsView: View {
    var body: some View {
        Form {
            Section {
                Text("""
                     Each External Data tile carries its own address and refresh rate, set \
                     from the tile's own Configure button in the layout editor.
                     """)
                .foregroundStyle(.secondary)
            } header: {
                Text("External Data")
            }
        }
        .navigationTitle("External Data")
    }
}

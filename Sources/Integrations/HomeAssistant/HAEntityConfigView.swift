import SwiftUI
import UniformTypeIdentifiers

/// Per-tile configuration for a `homeassistant.entity` tile: which entity it shows and
/// what to call it.
///
/// The entity is picked from the live list the client has already discovered rather than
/// typed. An `entity_id` is an exact string with no forgiveness for a typo, and a wrong
/// one fails silently — the tile just renders as unavailable, with nothing to indicate the
/// id was the problem.
struct HAEntityConfigView: View {
    @ObservedObject var client: HAClient
    @Binding var config: WidgetConfig

    @State private var search = ""
    @State private var imageError: String?

    private var entityID: String { config.string("entity_id") }

    private var display: HAEntityDisplay {
        get { HAEntityDisplay(config: config) }
        nonmutating set { config["display"] = newValue.rawValue }
    }

    private var matches: [HAState] {
        let all = client.states.values.sorted { $0.entityId < $1.entityId }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.entityId.lowercased().contains(query)
                || ($0.friendlyName?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        Form {
            Section("Entity") {
                if client.states.isEmpty {
                    // Distinguish "not connected" from "connected but nothing matched",
                    // so an empty list isn't mistaken for a broken picker.
                    Label("No entities discovered — connect Home Assistant in Settings first.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 16))
                } else {
                    LabeledContent("Selected") {
                        Text(entityID.isEmpty ? "None" : entityID)
                            .font(.system(size: 16, design: .monospaced))
                            .foregroundStyle(entityID.isEmpty ? .secondary : .primary)
                    }
                }
            }

            Section("Label") {
                TextField("Label", text: Binding(
                    get: { config.string("label") },
                    set: { config["label"] = $0 }
                ), prompt: Text("Shown above the value, e.g. \"Today\""))
            }

            Section("Display") {
                Picker("Style", selection: Binding(
                    get: { display },
                    set: { display = $0 }
                )) {
                    ForEach(HAEntityDisplay.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            }

            if display == .gauge {
                gaugeSection
                colorSection
                photoSection
            }

            TileAppearanceSection(config: $config)

            if !client.states.isEmpty {
                Section {
                    ForEach(matches, id: \.entityId) { state in
                        Button {
                            config["entity_id"] = state.entityId
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: HAIconMapping.symbol(for: state))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(state.entityId)
                                        .font(.system(size: 16, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if let name = state.friendlyName, name != state.entityId {
                                        Text(name)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if state.entityId == entityID {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Choose an entity (\(matches.count))")
                }
            }
        }
        .searchable(text: $search, prompt: "Search entities")
        .navigationTitle("Entity Tile")
    }

    // MARK: Color

    /// Quick picks so two gauges can be told apart at a glance from across the kitchen,
    /// with a full picker behind them for anything else.
    private static let presetColors: [(name: String, hex: String)] = [
        ("Blue", "#0A84FF"), ("Green", "#30D158"), ("Orange", "#FF9F0A"),
        ("Pink", "#FF375F"), ("Purple", "#BF5AF2"), ("Teal", "#40C8E0"),
    ]

    private var tint: Color {
        Color(hexString: config.string("gauge_color")) ?? .accentColor
    }

    private var colorSection: some View {
        Section {
            HStack(spacing: 12) {
                ForEach(Self.presetColors, id: \.hex) { preset in
                    Button {
                        config["gauge_color"] = preset.hex
                    } label: {
                        Circle()
                            .fill(Color(hexString: preset.hex) ?? .gray)
                            .frame(width: 26, height: 26)
                            .overlay {
                                Circle().strokeBorder(
                                    .white.opacity(isSelectedColor(preset.hex) ? 0.9 : 0),
                                    lineWidth: 2)
                            }
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }
            .padding(.vertical, 2)

            ColorPicker("Custom", selection: Binding(
                get: { tint },
                // `hexString` is nil only for a semantic color with no fixed RGB, which
                // the picker cannot produce — ignoring that case leaves the current value.
                set: { if let hex = $0.hexString { config["gauge_color"] = hex } }
            ), supportsOpacity: false)

            if !config.string("gauge_color").isEmpty {
                Button("Use Default Color", role: .destructive) {
                    config["gauge_color"] = ""
                }
            }
        } header: {
            Text("Color")
        }
    }

    private func isSelectedColor(_ hex: String) -> Bool {
        config.string("gauge_color").caseInsensitiveCompare(hex) == .orderedSame
    }

    // MARK: Gauge

    private var gaugeSection: some View {
        Section {
            LabeledContent("Empty at") {
                TextField("Minimum", value: numberBinding("gauge_min", default: HAGaugeDefault.minimum),
                          format: .number)
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    #endif
            }
            LabeledContent("Full at") {
                TextField("Maximum", value: numberBinding("gauge_max", default: HAGaugeDefault.maximum),
                          format: .number)
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    #endif
            }
        } header: {
            Text("Range")
        } footer: {
            Text("The arc fills between these values — for a step count, a daily target makes a good maximum. Non-numeric states show an empty arc.")
        }
    }

    private var photoSection: some View {
        Section {
            LabeledContent("Photo size") {
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { config.double("gauge_photo_scale") ?? HAGaugeDefault.photoScale },
                        set: { config["gauge_photo_scale"] = String(format: "%.2f", $0) }
                    ), in: 0.25...0.78, step: 0.02)
                    Text("\(Int((config.double("gauge_photo_scale") ?? HAGaugeDefault.photoScale) * 100))%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
            }

            HStack(spacing: 14) {
                gaugePhotoPreview
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 6) {
                    Button(hasPhoto ? "Replace Photo…" : "Choose Photo…") {
                        choosePhoto()
                    }
                    if hasPhoto {
                        Button("Remove Photo", role: .destructive) {
                            TileImageStore.shared.remove(named: config.string("image"))
                            config["image"] = ""
                        }
                    }
                }
            }
            if let imageError {
                Label(imageError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.system(size: 16))
            }
        } header: {
            Text("Photo")
        } footer: {
            Text("Shown in the middle of the gauge, cropped to a circle. The file is copied into the app, so moving or deleting the original is fine.")
        }
    }

    private var hasPhoto: Bool { !config.string("image").isEmpty }

    @ViewBuilder
    private var gaugePhotoPreview: some View {
        if let image = TileImageStore.shared.image(named: config.string("image")) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1) }
        } else {
            Circle()
                .fill(Color.secondary.opacity(0.15))
                .overlay {
                    Image(systemName: "pawprint.fill").foregroundStyle(.secondary)
                }
        }
    }

    private func choosePhoto() {
        imageError = nil
        ImageFilePicker.presentImagePicker { result in
            switch result {
            case .failure(let error):
                imageError = error.localizedDescription
            case .success(let data):
                do {
                    let previous = config.string("image")
                    config["image"] = try TileImageStore.shared.store(data: data)
                    // Only once the replacement is safely on disk.
                    TileImageStore.shared.remove(named: previous)
                } catch {
                    imageError = error.localizedDescription
                }
            }
        }
    }

    /// Bridges a numeric field to the string-keyed config, leaving the key untouched when
    /// the field is cleared so the renderer falls back to its default.
    private func numberBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: { config.double(key) ?? fallback },
            set: { config[key] = String($0) }
        )
    }
}

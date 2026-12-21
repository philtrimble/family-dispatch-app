#if canImport(HomeKit)
import SwiftUI
import HomeKit

/// Defaults for an accessory-status tile, shared by the renderer and its editor.
enum AccessoryStatusDefault {
    /// 0 fits as many columns as the tile is wide.
    static let columns: Int = 0
    static let showsRoom: Bool = true
    static let showsState: Bool = true
}

/// `homekit.accessories` — the state of chosen HomeKit devices at a glance.
///
/// Read-only on purpose. This is a status board on a wall in a kitchen: a tile that could
/// be tapped is a tile that gets unlocked by someone leaning on the counter. Control stays
/// in the Home app.
struct AccessoryStatusView: View {
    @ObservedObject var integration: HomeKitIntegration
    let config: WidgetConfig

    @Environment(\.tileAppearance) private var appearance

    private var columnCount: Int { config.int("columns") ?? AccessoryStatusDefault.columns }
    private var showsRoom: Bool { (config.int("show_room") ?? 1) != 0 }
    private var showsState: Bool { (config.int("show_state") ?? 1) != 0 }

    /// The chosen devices, in the chosen order. Ids that no longer resolve are dropped
    /// rather than drawn as blanks, so removing a device from Home degrades quietly.
    private var shown: [AccessoryStatus] {
        let ids = config.string("accessories")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !ids.isEmpty else { return integration.accessories }
        return ids.compactMap { id in integration.accessories.first { $0.id == id } }
    }

    /// Why the tile is empty — which is not always "nothing is paired".
    ///
    /// `shown` matches saved ids against the devices *this* Mac discovered, and HomeKit's
    /// accessory and service identifiers are per-device: a layout copied from another Mac
    /// arrives carrying ids that resolve to nothing here, even though the same devices are
    /// present under different ids. Telling someone to pair devices they already paired
    /// sends them off to fix something that is not broken, so the two cases are separated.
    private var emptyMessage: String {
        guard !integration.accessories.isEmpty else {
            return "No HomeKit devices found on this Mac. Pair them in the Home app on your iPhone, then pick them in this tile's settings."
        }
        let count = integration.accessories.count
        return "None of this tile's saved devices are on this Mac, but \(count) other\(count == 1 ? " is" : "s are") available. Open Configure and pick them again."
    }

    private var columns: [GridItem] {
        guard columnCount > 0 else { return [GridItem(.adaptive(minimum: 108), spacing: 8)] }
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
    }

    var body: some View {
        content
            .boardTile("Home")
            .onAppear { integration.start() }
    }

    @ViewBuilder
    private var content: some View {
        switch integration.status {
        case .connecting:
            placeholder(symbol: "house", message: "Loading accessories…")
        case .error(let message):
            placeholder(symbol: "exclamationmark.triangle", message: message)
        case .notConfigured, .connected:
            if shown.isEmpty {
                placeholder(symbol: "house", message: emptyMessage)
            } else {
                grid
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(shown) { status in
                    cell(status)
                }
            }
        }
    }

    private func cell(_ status: AccessoryStatus) -> some View {
        let active = AccessoryPresentation.isActive(kind: status.kind, reading: status.reading)
        let tint: Color = status.isReachable ? (active ? .accentColor : .secondary) : .secondary

        return VStack(spacing: 4) {
            Image(systemName: AccessoryPresentation.symbol(kind: status.kind,
                                                           reading: status.reading))
                .font(.system(size: appearance.scaled(22)))
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
                .frame(height: appearance.scaled(26))

            Text(status.name)
                .font(.system(size: appearance.scaled(11), weight: .medium,
                              design: appearance.fontDesign))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if showsState {
                Text(stateText(status))
                    .font(.system(size: appearance.scaled(10), design: appearance.fontDesign))
                    .foregroundStyle(active ? tint : .secondary)
                    .lineLimit(1)
            }

            if showsRoom, let room = status.roomName, !room.isEmpty {
                Text(room)
                    .font(.system(size: appearance.scaled(9)))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.05))
        }
        // An unreachable device keeps its last known reading, so say so rather than
        // presenting stale state as current.
        .opacity(status.isReachable ? 1 : 0.45)
    }

    private func stateText(_ status: AccessoryStatus) -> String {
        guard status.isReachable else { return "No response" }
        return AccessoryPresentation.stateText(kind: status.kind, reading: status.reading)
    }

    private func placeholder(symbol: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(appearance.font(24))
                .foregroundStyle(.secondary)
            Text(message)
                .font(appearance.font(16))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Per-tile configuration: which devices, in what order, and how much detail per cell.
struct AccessoryStatusConfigView: View {
    @ObservedObject var integration: HomeKitIntegration
    @Binding var config: WidgetConfig

    @State private var search = ""

    private var selectedIDs: [String] {
        let available = Set(integration.accessories.map(\.id))
        return config.string("accessories")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { available.contains($0) }
    }

    /// Chosen devices first in their order, then everything else — so the order being
    /// edited is the order shown.
    private var rows: [(status: AccessoryStatus, isOn: Bool)] {
        let all = matches
        let chosen = selectedIDs
        guard !chosen.isEmpty else { return all.map { ($0, true) } }
        let picked = chosen.compactMap { id in all.first { $0.id == id } }
        let rest = all.filter { !chosen.contains($0.id) }
        return picked.map { ($0, true) } + rest.map { ($0, false) }
    }

    private var matches: [AccessoryStatus] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return integration.accessories }
        return integration.accessories.filter {
            $0.name.lowercased().contains(query)
                || ($0.roomName?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Grid width", selection: Binding(
                    get: { config.int("columns") ?? AccessoryStatusDefault.columns },
                    set: { config["columns"] = String($0) }
                )) {
                    Text("Fit automatically").tag(0)
                    ForEach(1...6, id: \.self) { count in
                        Text("\(count) wide").tag(count)
                    }
                }

                Toggle("Show state", isOn: Binding(
                    get: { (config.int("show_state") ?? 1) != 0 },
                    set: { config["show_state"] = $0 ? "1" : "0" }
                ))

                Toggle("Show room", isOn: Binding(
                    get: { (config.int("show_room") ?? 1) != 0 },
                    set: { config["show_room"] = $0 ? "1" : "0" }
                ))
            } header: {
                Text("Layout")
            }

            Section {
                if integration.accessories.isEmpty {
                    Text("No devices found. Pair accessories in the Home app on your iPhone — this board only displays them, it cannot add them.")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.status.id) { index, row in
                        deviceRow(row.status, isOn: row.isOn, at: index)
                    }
                }
            } header: {
                Text("Devices")
            } footer: {
                Text("Shown in this order. With none selected, every device appears.")
            }

            TileAppearanceSection(config: $config)
        }
        .searchable(text: $search, prompt: "Search devices")
        .navigationTitle("Home Status")
    }

    private func deviceRow(_ status: AccessoryStatus, isOn: Bool, at index: Int) -> some View {
        HStack(spacing: 10) {
            Button {
                toggle(status)
            } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Image(systemName: AccessoryPresentation.symbol(kind: status.kind,
                                                           reading: status.reading))
                .foregroundStyle(.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(status.name).lineLimit(1)
                if let room = status.roomName, !room.isEmpty {
                    Text(room).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }

            Spacer()

            // The live reading doubles as confirmation you picked the right device.
            Text(AccessoryPresentation.stateText(kind: status.kind, reading: status.reading))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)

            Button { move(status, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.plain)
                .disabled(!isOn || index == 0)
            Button { move(status, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.plain)
                .disabled(!isOn || index >= selectedCount - 1)
        }
    }

    private var selectedCount: Int {
        selectedIDs.isEmpty ? integration.accessories.count : selectedIDs.count
    }

    /// Materialise the implicit "all" before removing one, so the first uncheck doesn't
    /// read as every other device disappearing.
    private func toggle(_ status: AccessoryStatus) {
        var ids = selectedIDs.isEmpty ? integration.accessories.map(\.id) : selectedIDs
        if let existing = ids.firstIndex(of: status.id) {
            ids.remove(at: existing)
        } else {
            ids.append(status.id)
        }
        config["accessories"] = ids.joined(separator: ",")
    }

    private func move(_ status: AccessoryStatus, by offset: Int) {
        var ids = selectedIDs.isEmpty ? integration.accessories.map(\.id) : selectedIDs
        guard let from = ids.firstIndex(of: status.id) else { return }
        let to = from + offset
        guard ids.indices.contains(to) else { return }
        ids.swapAt(from, to)
        config["accessories"] = ids.joined(separator: ",")
    }
}
#endif

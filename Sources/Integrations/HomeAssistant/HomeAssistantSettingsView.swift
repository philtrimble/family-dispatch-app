import SwiftUI

/// Settings page for the Home Assistant integration:
///   • base URL + secure token fields,
///   • a "Test connection" button that pings the REST API with the entered credentials,
///   • once connected, a searchable list of discovered entity ids to help the user fill in
///     the `entity_id` config on their tiles.
struct HomeAssistantSettingsView: View {
    @ObservedObject var integration: HomeAssistantIntegration
    @ObservedObject var client: HAClient

    @State private var baseURLString: String
    @State private var token: String
    @State private var search = ""
    @State private var testState: TestState = .idle

    /// A stock HA install answers here, so it is worth prefilling rather than offering as
    /// placeholder text. A `prompt` renders in the same gray as real input, which reads as
    /// an already-populated field and leaves both buttons mysteriously disabled.
    private static let defaultBaseURL = "http://homeassistant.local:8123"

    init(integration: HomeAssistantIntegration) {
        self.integration = integration
        self.client = integration.client
        let saved = integration.baseURLString.trimmingCharacters(in: .whitespaces)
        _baseURLString = State(initialValue: saved.isEmpty ? Self.defaultBaseURL : saved)
        _token = State(initialValue: integration.token ?? "")
    }

    private enum TestState: Equatable {
        case idle
        case testing
        case success(String)
        case failure(String)
    }

    var body: some View {
        Form {
            Section("Connection") {
                TextField("Base URL", text: $baseURLString, prompt: Text(Self.defaultBaseURL))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif

                SecureField("Long-Lived Access Token", text: $token)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                HStack {
                    Button("Save & Connect") { save() }
                        .disabled(!hasCredentials)
                    Spacer()
                    Button {
                        Task { await testConnection() }
                    } label: {
                        if testState == .testing {
                            ProgressView()
                        } else {
                            Text("Test connection")
                        }
                    }
                    .disabled(!canTest)
                }

                testResultRow
            }

            Section("Status") {
                LabeledContent("Connection", value: statusText)
                    .foregroundStyle(statusColor)
            }

            if client.connection == .authenticated || !client.states.isEmpty {
                Section {
                    if filteredEntities.isEmpty {
                        Text(client.states.isEmpty
                             ? "No entities discovered yet."
                             : "No entities match \"\(search)\".")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredEntities, id: \.entityId) { state in
                            EntityRow(state: state)
                        }
                    }
                } header: {
                    Text("Discovered entities (\(client.states.count))")
                } footer: {
                    Text("Use an entity id above as the \"entity_id\" value on a Home Assistant tile.")
                }
            }
        }
        .searchable(text: $search, prompt: "Search entities")
        .navigationTitle("Home Assistant")
    }

    // MARK: Derived UI state

    /// Both fields filled in. Saving without a token used to be allowed, which persisted a
    /// credential-less config that could only fail later at connect time, well away from
    /// the field that caused it.
    private var hasCredentials: Bool {
        !baseURLString.trimmingCharacters(in: .whitespaces).isEmpty
            && !token.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var canTest: Bool {
        hasCredentials && testState != .testing
    }

    private var filteredEntities: [HAState] {
        let all = client.states.values.sorted { $0.entityId < $1.entityId }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.entityId.lowercased().contains(query)
                || ($0.friendlyName?.lowercased().contains(query) ?? false)
        }
    }

    @ViewBuilder
    private var testResultRow: some View {
        switch testState {
        case .idle, .testing:
            EmptyView()
        case .success(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.system(size: 16))
        case .failure(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.system(size: 16))
        }
    }

    private var statusText: String {
        switch integration.status {
        case .notConfigured: return "Not configured"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .error(let m): return m
        }
    }

    private var statusColor: Color {
        switch integration.status {
        case .connected: return .green
        case .connecting: return .yellow
        case .notConfigured: return .secondary
        case .error: return .red
        }
    }

    // MARK: Actions

    private func save() {
        integration.saveConfiguration(baseURLString: baseURLString, token: token)
        testState = .idle
    }

    private func testConnection() async {
        testState = .testing
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL) else {
            testState = .failure("Invalid URL")
            return
        }
        do {
            let message = try await HAClient.ping(baseURL: url, token: trimmedToken)
            testState = .success(message)
        } catch {
            testState = .failure(error.localizedDescription)
        }
    }
}

private struct EntityRow: View {
    let state: HAState

    var body: some View {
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
            Text(state.isUnavailable ? "—" : state.state + (state.unitOfMeasurement.map { " \($0)" } ?? ""))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

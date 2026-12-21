import SwiftUI

/// Customer-facing settings. Phase 0 provides the shell + per-integration settings pages
/// (each integration supplies its own via `makeSettingsView()`); Phase 2 adds the
/// drag/resize layout editor, entered from the Board section below. Phase 4 adds
/// account/subscription.
struct SettingsView: View {
    @EnvironmentObject private var registry: WidgetRegistry
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var startup = StartupController()
    @State private var startupProblem: String?

    /// Invoked after this sheet dismisses, so the editor takes over the whole board
    /// instead of being cramped inside the settings sheet.
    var onEditLayout: () -> Void = {}

    var body: some View {
        NavigationStack {
            List {
                Section("Integrations") {
                    ForEach(registry.integrations, id: \.id) { integration in
                        NavigationLink {
                            integration.makeSettingsView()
                                .navigationTitle(integration.displayName)
                        } label: {
                            HStack {
                                Text(integration.displayName)
                                Spacer()
                                StatusBadge(status: integration.status)
                            }
                        }
                    }
                }
                Section("Board") {
                    Button {
                        dismiss()
                        onEditLayout()
                    } label: {
                        Label("Edit Layout", systemImage: "square.grid.3x3")
                    }
                }

                Section {
                    Toggle("Open Family Dispatch when this Mac starts up", isOn: Binding(
                        get: { startup.availability == .enabled },
                        set: { startupProblem = startup.setEnabled($0) }
                    ))
                    .disabled(isStartupUnsupported)

                    if startup.availability == .awaitingApproval {
                        Label("Approve Family Dispatch under System Settings > General > Login Items & Extensions.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                    }
                    if case let .unsupported(reason) = startup.availability {
                        Text(reason)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    if let startupProblem {
                        Text(startupProblem)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Startup")
                } footer: {
                    Text("""
                         After a power cut the board comes back on its own. The registration \
                         is tied to where the app lives, so moving Family Dispatch out of its folder \
                         will quietly undo this.
                         """)
                }

                Section {
                    Toggle("Keep this Mac awake while the board is open", isOn: Binding(
                        get: { KeepAwakeController.isEnabled(in: settings) },
                        set: { AppComposition.shared.keepAwake.setEnabled($0, in: settings) }
                    ))
                    Toggle("Fill the screen", isOn: Binding(
                        get: { KioskDisplayPreference.isEnabled(in: settings) },
                        set: { KioskDisplayPreference.setEnabled($0, in: settings) }
                    ))
                } header: {
                    Text("Display")
                } footer: {
                    Text("""
                         A wall panel needs the first of these on, or the screen blanks and \
                         the board is gone until someone touches the Mac. Filling the screen \
                         keeps the board on the desktop you are looking at instead of taking \
                         a space of its own, so it survives a restart; it takes effect the \
                         next time Family Dispatch opens.
                         """)
                }

                AboutSection()
            }
            .navigationTitle("Settings")
            // macOS may change the login-item state behind the app's back, from System
            // Settings, so the toggle is re-read whenever this sheet is opened.
            .onAppear { startup.refresh() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private extension SettingsView {
    var isStartupUnsupported: Bool {
        if case .unsupported = startup.availability { return true }
        return false
    }
}

/// Version, and the two links the App Store requires a listing to carry.
///
/// The privacy policy link is not decoration: App Store Connect will not accept a
/// submission without a reachable policy URL, and a policy that exists only in the listing
/// — where nobody installing the app ever looks — is worse than useless. Both URLs point at
/// GitHub Pages served from this repository's `docs/` folder, so the policy is versioned
/// alongside the code that has to match it.
struct AboutSection: View {
    /// Single source for both links. Changing the repository name or renaming the app means
    /// changing these, and the privacy page's own footer, together.
    static let privacyPolicyURL = URL(string: "https://philtrimble.github.io/family-dispatch/privacy.html")!
    static let supportURL = URL(string: "https://philtrimble.github.io/family-dispatch/")!

    var body: some View {
        Section {
            LabeledContent("Version", value: Self.versionString)
            Link(destination: Self.privacyPolicyURL) {
                Label("Privacy Policy", systemImage: "hand.raised")
            }
            Link(destination: Self.supportURL) {
                Label("Support", systemImage: "questionmark.circle")
            }
        } header: {
            Text("About")
        } footer: {
            Text("""
                 Family Dispatch sends nothing to its developer. Weather comes from Apple; \
                 everything else stays on this Mac or goes only to the devices you configure.
                 """)
        }
    }

    /// e.g. "1.0 (80)". Read from the bundle rather than hard-coded so it cannot drift from
    /// what was actually installed — the whole reason the build number is the commit count.
    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }
}

struct StatusBadge: View {
    let status: IntegrationStatus
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(color)
    }
    private var text: String {
        switch status {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .notConfigured: return "Set up"
        case .error(let m): return m
        }
    }
    private var color: Color {
        switch status {
        case .connected: return .green
        case .connecting: return .yellow
        case .notConfigured: return .secondary
        case .error: return .red
        }
    }
}

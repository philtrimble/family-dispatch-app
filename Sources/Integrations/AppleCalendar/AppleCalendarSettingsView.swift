import SwiftUI
import EventKit

/// Settings for the Apple Calendar integration: grant access, then choose which calendars
/// feed the agenda tile. Selection is saved to the "calendar_ids" preference.
struct AppleCalendarSettingsView: View {
    @ObservedObject var integration: AppleCalendarIntegration

    var body: some View {
        Form {
            Section("Access") {
                Button("Grant Calendar Access") {
                    integration.requestAccess()
                }
                .disabled(integration.status == .connected)

                statusRow
            }

            if integration.status == .connected, integration.selectionLooksForeign {
                Section {
                    Label("\(integration.unresolvedCalendarPins.count) of "
                          + "\(integration.unresolvedCalendarPins.count + integration.resolvedCalendarCount) "
                          + "selected calendars aren't on this Mac",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)

                    ForEach(integration.unresolvedCalendarPins, id: \.id) { pin in
                        Text(pin.name.map { name in
                            pin.source.map { "\(name) — \($0)" } ?? name
                        } ?? pin.id)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }

                    Text("The board is reading \(integration.resolvedCalendarCount) of "
                         + "\(integration.eventCalendars.count) calendars here.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)

                    Button("Tick Every Calendar on This Mac") {
                        integration.selectAllCalendars()
                    }
                    Button("Forget the Ones That Don't Exist Here") {
                        integration.forgetUnresolvedCalendars()
                    }
                } header: {
                    Text("Selection")
                } footer: {
                    Text("Calendar identifiers are issued per Mac and reissued whenever the local calendar database is rebuilt, so a board copied between machines — or one whose account was re-added — arrives pointing at calendars that no longer exist. The board now stores each calendar's name alongside its identifier and re-points the choice automatically, so this list holds only the ones it could not place: a calendar that was removed, or one whose name is shared by several accounts and so cannot be matched without guessing. Re-tick what you want below, or use either button.")
                }
            }

            if integration.status == .connected, !integration.calendarOverlaps.isEmpty {
                Section {
                    ForEach(integration.calendarOverlaps) { overlap in
                        VStack(alignment: .leading, spacing: 4) {
                            Label("\(overlap.sharedEventCount) of the same "
                                  + (overlap.sharedEventCount == 1 ? "event" : "events"),
                                  systemImage: "doc.on.doc")
                                .foregroundStyle(.orange)
                            ForEach(overlap.calendarTitles, id: \.self) { title in
                                Text(title)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Overlapping Calendars")
                } footer: {
                    Text("These ticked calendars are feeding the board the same events, so those events appear on it more than once. Nothing is wrong with the board or the calendars — US public holidays in particular arrive from most accounts, so having several accounts means having several copies. Untick the ones you do not want below; the board shows exactly what is ticked and never drops an event on its own, because it cannot tell a repeated holiday from two children with the same activity at the same hour.")
                }
            }

            if integration.status == .connected {
                Section {
                    if integration.eventCalendars.isEmpty {
                        Text("No calendars found. Add an account in System Settings › Internet Accounts.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    } else {
                        LabeledContent("Reading") {
                            Text("\(integration.resolvedCalendarCount) of \(integration.eventCalendars.count)")
                                .foregroundStyle(.secondary)
                        }
                        Button("Tick Every Calendar") { integration.selectAllCalendars() }
                        Button("Untick Every Calendar") { integration.deselectAllCalendars() }
                            .disabled(integration.resolvedCalendarCount == 0)
                    }
                } header: {
                    Text("Calendars")
                } footer: {
                    Text("Any Google, Exchange, or iCloud account added in System Settings appears here, grouped below by the account it belongs to. Unticking every calendar shows an empty agenda — it does not fall back to showing all of them.")
                }

                ForEach(integration.calendarsByAccount) { group in
                    Section(group.account) {
                        ForEach(group.calendars, id: \.calendarIdentifier) { calendar in
                            Toggle(isOn: binding(for: calendar)) {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(integration.color(for: calendar.cgColor))
                                        .frame(width: 12, height: 12)
                                    Text(calendar.title)
                                }
                            }
                        }
                    }
                }

                Section {
                    Stepper(value: Binding(
                        get: { integration.refreshSeconds },
                        set: { integration.setRefreshSeconds($0) }
                    ), in: 10...600, step: 10) {
                        LabeledContent("Re-read calendars every",
                                       value: "\(Int(integration.refreshSeconds))s")
                    }
                } header: {
                    Text("Refresh")
                } footer: {
                    Text("The board already redraws the moment a change lands on this Mac. This is the backstop for the changes that arrive without one — an iCloud or Google sync that completes while the board is idle, a notification missed during sleep, and the date rolling over at midnight. It re-reads the local calendar store; it cannot make an account sync sooner than the system does.")
                }
            }
        }
        .onAppear { integration.refreshAuthorization() }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch integration.status {
        case .connected:
            Label("Access granted", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .notConfigured:
            Label("Not yet granted", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        case .connecting:
            Label("Requesting…", systemImage: "clock")
                .foregroundStyle(.secondary)
        case .error(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private func binding(for calendar: EKCalendar) -> Binding<Bool> {
        Binding(
            get: { integration.isSelected(calendar) },
            set: { integration.setSelected(calendar, $0) }
        )
    }
}

import SwiftUI
import Combine
import EventKit

/// Apple Calendar (EventKit) integration.
///
/// Surfaces the user's calendars from macOS/iOS. Any Google/Exchange/iCloud account added
/// in System Settings › Internet Accounts already appears here as `EKCalendar`s, so this one
/// integration covers "everything the OS knows about" — a dedicated direct-Google-API
/// integration comes later.
///
/// Follows the reference shape from `DateTimeIntegration`:
///   1. an `ObservableObject` owning state + a `start()` lifecycle,
///   2. a `descriptors` array mapping `WidgetKind`s to SwiftUI views,
///   3. a `makeSettingsView()` for configuration (access + calendar selection).
///
/// Provides one widget:
///   • `applecalendar.agenda` — a scrollable agenda grouped by day (DAKboard center column).
@MainActor
final class AppleCalendarIntegration: ObservableObject, Integration {
    let id = "applecalendar"
    let displayName = "Apple Calendar"

    /// How far ahead to fetch. ~35 days keeps a full month-plus of agenda in view.
    private let horizonDays = 35
    /// How far *back* to fetch, so the month grid's current week is complete.
    static let lookbackDays = 7
    /// Comma-separated `EKCalendar.calendarIdentifier`s the user opted into.
    private let calendarIDsKey = "calendar_ids"

    // MARK: Published state (drives the widget + settings views)

    /// The current authorization state; `status` is derived from this.
    @Published private(set) var authStatus: EKAuthorizationStatus =
        EKEventStore.authorizationStatus(for: .event)
    /// Event calendars available on the device (populated once authorized).
    @Published private(set) var eventCalendars: [EKCalendar] = []
    /// Events grouped by day, covering `lookbackDays` back through `horizonDays` ahead.
    /// The month grid needs the earlier part to fill the current week; the agenda does not
    /// — use `upcomingDays` for anything that should start at today.
    @Published private(set) var days: [AgendaDay] = []

    /// `days` from today forward. What a "what's next" list wants.
    var upcomingDays: [AgendaDay] {
        let today = Calendar.current.startOfDay(for: Date())
        return days.filter { Calendar.current.startOfDay(for: $0.date) >= today }
    }

    /// The set of selected calendar identifiers. `nil` means "all event calendars" (default);
    /// an explicit (possibly empty) set means the user made a choice in Settings.
    ///
    /// Derived from `selectedPins` once the calendars are known, so a choice whose
    /// identifiers were reissued still resolves by name. Before that it holds the stored
    /// identifiers as-is.
    @Published private(set) var selectedCalendarIDs: Set<String>?

    /// The stored choice, each identifier carrying the calendar's name and account.
    ///
    /// This is the durable form: identifiers are reissued whenever the local calendar
    /// database is rebuilt, names are not.
    @Published private(set) var selectedPins: [CalendarPin]?

    private let settings: SettingsStore
    private let store = EKEventStore()
    private var safetyTimer: AnyCancellable?
    private var storeChangedObserver: NSObjectProtocol?

    init(settings: SettingsStore) {
        self.settings = settings
        // Restore calendar selection: absent pref => nil (all); present (even "") => explicit set.
        if let raw = settings.pref(id, calendarIDsKey) {
            let pins = CalendarSelection.parse(raw)
            selectedPins = pins
            // Resolution needs the calendar list, which arrives with authorization. Until
            // then the stored identifiers stand in, so a board that is already correct
            // draws immediately rather than waiting a round trip to say so.
            selectedCalendarIDs = Set(pins.map(\.id))
        } else {
            selectedPins = nil
            selectedCalendarIDs = nil
        }
    }

    /// `isolated` so the deinit runs on the main actor and may touch `storeChangedObserver`,
    /// which is main-actor state like the rest of this class. A plain `deinit` is nonisolated
    /// and cannot, which strict concurrency rejects. The alternative — moving teardown to an
    /// explicit `stop()` — would add a lifecycle method to `Integration` that nothing calls,
    /// since `AppComposition.shared` holds every integration for the life of the process.
    isolated deinit {
        if let observer = storeChangedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: Integration

    var status: IntegrationStatus {
        switch authStatus {
        case .notDetermined:
            return .notConfigured
        case .fullAccess:
            return .connected
        case .denied, .restricted, .writeOnly:
            return .error("Calendar access denied")
        @unknown default:
            return .error("Calendar access denied")
        }
    }

    var isAuthorized: Bool {
        if case .fullAccess = authStatus { return true }
        return false
    }

    /// How often the store is re-read, regardless of change notifications.
    ///
    /// `EKEventStoreChanged` covers edits that land locally, but it is not the only way the
    /// board goes stale: a CalDAV or iCloud sync that arrives while the app is idle, a
    /// notification missed during sleep, and plain midnight rollover all leave a board
    /// showing yesterday. A minute is short enough that none of those are visible and cheap
    /// enough not to matter — the query is against the local store, not the network.
    static let defaultRefreshSeconds: Double = 60
    private static let refreshSecondsKey = "refresh_seconds"

    /// Clamped: this comes from hand-editable JSON, and a 0 would spin the main actor.
    var refreshSeconds: Double {
        let stored = settings.pref(id, Self.refreshSecondsKey).flatMap(Double.init)
        return min(max(stored ?? Self.defaultRefreshSeconds, 10), 3600)
    }

    func setRefreshSeconds(_ seconds: Double) {
        settings.setPref(id, Self.refreshSecondsKey, String(Int(seconds)))
        startRefreshTimer()
    }

    func start() {
        // Returns before EventKit: no store observer, no authorization request, no read of
        // anyone's calendars. The month grid renders from `days` either way, so it is the
        // real widget drawing invented events.
        if DemoMode.isActive {
            days = DemoFixtures.calendarDays()
            return
        }
        observeStoreChanges()
        refreshAuthorization()
        startRefreshTimer()
    }

    private func startRefreshTimer() {
        safetyTimer?.cancel()
        safetyTimer = Timer.publish(every: refreshSeconds, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.loadEvents() }
    }

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "applecalendar.agenda",
                             displayName: "Calendar Agenda",
                             refreshPolicy: .push,
                             makeConfigView: { config in
                AnyView(AppleCalendarAgendaConfigView(config: config))
            }) { [weak self] config in
                AnyView(AppleCalendarAgendaView(integration: self, config: config))
            },
            WidgetDescriptor(kind: "applecalendar.month",
                             displayName: "Calendar Month",
                             refreshPolicy: .push,
                             makeConfigView: { config in
                AnyView(CalendarMonthConfigView(config: config))
            }) { [weak self] config in
                AnyView(CalendarMonthView(integration: self, config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(AppleCalendarSettingsView(integration: self))
    }

    // MARK: Authorization

    /// Prompt for full calendar access (iOS 17+/macOS 14+).
    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] _, _ in
            Task { @MainActor in self?.refreshAuthorization() }
        }
    }

    /// Re-read the authorization status and, if authorized, refresh calendars + events.
    func refreshAuthorization() {
        authStatus = EKEventStore.authorizationStatus(for: .event)
        if isAuthorized {
            refreshCalendars()
            loadEvents()
        } else {
            eventCalendars = []
            days = []
        }
    }

    // MARK: Calendars

    /// Re-read the calendar list, but only once access exists — querying the store before
    /// that returns nothing, which would read as "every calendar disappeared" and heal the
    /// selection against an empty list.
    private func refreshCalendarsIfAuthorized() {
        guard isAuthorized else { return }
        refreshCalendars()
    }

    private func refreshCalendars() {
        eventCalendars = store.calendars(for: .event)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        healSelectionIfNeeded()
    }

    /// The calendars on this Mac, reduced to what name matching needs.
    var calendarRefs: [CalendarRef] {
        eventCalendars.map {
            CalendarRef(id: $0.calendarIdentifier,
                        name: $0.title,
                        source: $0.source?.title ?? "")
        }
    }

    /// Re-point the stored choice at the calendars it names, and persist the result.
    ///
    /// Runs on every calendar refresh because that is when identifiers change underneath
    /// us: re-adding an account rebuilds the local database and reissues all of them. The
    /// work is a dictionary lookup per pin, so doing it on the refresh tick costs nothing
    /// and means the board repairs itself without anyone opening Settings.
    private func healSelectionIfNeeded() {
        guard !eventCalendars.isEmpty, let pins = selectedPins, !pins.isEmpty else { return }
        let resolved = CalendarSelection.resolve(pins: pins, available: calendarRefs)
        selectedCalendarIDs = Set(resolved.ids)
        guard resolved.didHeal else { return }
        selectedPins = resolved.pins
        settings.setPref(id, calendarIDsKey, CalendarSelection.format(resolved.pins))
    }

    /// The stored choice for a set of identifiers, each carrying its calendar's name.
    private func pins(for ids: Set<String>) -> [CalendarPin] {
        var byID: [String: CalendarRef] = [:]
        for ref in calendarRefs where byID[ref.id] == nil { byID[ref.id] = ref }
        return ids.sorted().map { id in
            guard let ref = byID[id] else {
                // Not on this Mac: keep whatever description the stored pin already had,
                // so an account that is merely signed out does not lose its name.
                return selectedPins?.first { $0.id == id } ?? CalendarPin(id: id)
            }
            return CalendarPin(id: ref.id, name: ref.name, source: ref.source)
        }
    }

    /// Persist a selection in the name-carrying format.
    private func write(_ ids: Set<String>) {
        let pins = pins(for: ids)
        selectedPins = pins
        selectedCalendarIDs = ids
        settings.setPref(id, calendarIDsKey, CalendarSelection.format(pins))
    }

    func isSelected(_ calendar: EKCalendar) -> Bool {
        guard let selected = selectedCalendarIDs else { return true } // nil => all
        return selected.contains(calendar.calendarIdentifier)
    }

    func setSelected(_ calendar: EKCalendar, _ on: Bool) {
        // Expand "all" into a concrete set before mutating so unchecks are honored.
        var selected = selectedCalendarIDs ?? Set(eventCalendars.map(\.calendarIdentifier))
        if on {
            selected.insert(calendar.calendarIdentifier)
        } else {
            selected.remove(calendar.calendarIdentifier)
        }
        write(selected)
        loadEvents()
    }

    // MARK: Selection health

    private var availableCalendarIDs: Set<String> {
        Set(eventCalendars.map(\.calendarIdentifier))
    }

    /// Chosen calendars that could not be found on this Mac, by identifier *or* by name.
    ///
    /// Reported from the pins rather than from `selectedCalendarIDs`, which holds only what
    /// resolved: once healing runs, anything that matched is already pointing at a live
    /// calendar, and what remains here is genuinely lost rather than merely reissued.
    var unresolvedCalendarPins: [CalendarPin] {
        guard let pins = selectedPins, !eventCalendars.isEmpty else { return [] }
        return CalendarSelection.unresolvedPins(pins: pins, available: calendarRefs)
    }

    /// Named for the warning it drives: the stored choice still points at calendars that
    /// are not here, after name matching has had its turn.
    var selectionLooksForeign: Bool {
        !unresolvedCalendarPins.isEmpty
    }

    /// How many calendars the board is actually reading, as opposed to how many were ticked.
    var resolvedCalendarCount: Int {
        guard let selected = selectedCalendarIDs else { return eventCalendars.count }
        return selected.intersection(availableCalendarIDs).count
    }

    /// Drop the identifiers that match nothing here, so the stored choice says what the
    /// board is really doing.
    func forgetUnresolvedCalendars() {
        guard let pruned = CalendarSelection.pruned(selected: selectedCalendarIDs,
                                                    available: availableCalendarIDs) else {
            // Pruning would leave nothing, which `pruned` reports as "every calendar"
            // rather than a deliberate blackout.
            selectAllCalendars()
            return
        }
        write(pruned)
        loadEvents()
    }

    /// Tick every calendar this Mac has.
    func selectAllCalendars() {
        selectedPins = nil
        selectedCalendarIDs = nil
        settings.setPref(id, calendarIDsKey, nil)
        loadEvents()
    }

    /// Which calendar identifiers a fetch should cover.
    ///
    /// `nil` means the user has never chosen, so everything. An *explicitly empty* choice is
    /// not the same thing: unticking the last calendar in Settings used to fall into the same
    /// branch as "never chosen" and put every calendar back on the board — the exact opposite
    /// of what was asked, and `loadEvents`'s own comment already claimed the other behaviour.
    nonisolated static func calendarIDsToFetch(selected: Set<String>?,
                                               available: Set<String>) -> Set<String> {
        guard let selected else { return available }
        return selected.intersection(available)
    }

    /// The calendars to actually fetch from. `nil` selection => all event calendars.
    private func fetchCalendars() -> [EKCalendar] {
        let wanted = Self.calendarIDsToFetch(selected: selectedCalendarIDs,
                                            available: availableCalendarIDs)
        return eventCalendars.filter { wanted.contains($0.calendarIdentifier) }
    }

    // MARK: Events

    func loadEvents() {
        guard isAuthorized else { days = []; return }
        let calendars = fetchCalendars()
        // An explicitly-empty selection means "show nothing".
        guard !calendars.isEmpty else { days = []; return }

        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        // Reach back a week: the month grid starts at the *week* containing today, whose
        // first day can be up to six days in the past. Without this those cells render
        // empty even though the events exist. The agenda ignores anything before today.
        let start = calendar.date(byAdding: .day, value: -Self.lookbackDays, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: horizonDays, to: today) ?? now

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        let items = store.events(matching: predicate)
            .compactMap { AgendaItem(event: $0) }

        let window = calendar.startOfDay(for: start)...calendar.startOfDay(for: end)
        days = Self.group(items, window: window, calendar: calendar)
    }

    /// Which ticked calendars are delivering the same events as each other.
    ///
    /// Overlapping calendars are normal and, until now, invisible: this Mac has four
    /// calendars carrying US public holidays — two of them both called "US Holidays", from
    /// different accounts — so every holiday reached the board four times. The copies sync
    /// within seconds of each other, which is what made them look like something the board
    /// was creating rather than something it was handed.
    ///
    /// This only *reports*. Collapsing them automatically was the first attempt and it is
    /// the wrong trade: the board cannot tell four copies of Christmas from two children
    /// with "Soccer" at the same hour on separate calendars, and silently dropping the
    /// second child is worse than showing a holiday twice. So the choice stays with the
    /// person, and Settings' job is to make the overlap visible enough to act on.
    nonisolated static func overlaps(in items: [AgendaItem], calendar: Calendar) -> [CalendarOverlap] {
        // One entry per occurrence per calendar: the same event repeated across days of a
        // multi-day run must not read as a calendar overlapping itself.
        var calendarsByOccurrence: [String: Set<String>] = [:]
        for item in items {
            calendarsByOccurrence[occurrenceKey(item, calendar: calendar), default: []]
                .insert(item.calendarTitle)
        }

        var sharedCounts: [Set<String>: Int] = [:]
        for (_, titles) in calendarsByOccurrence where titles.count > 1 {
            sharedCounts[titles, default: 0] += 1
        }

        return sharedCounts
            .map { CalendarOverlap(calendarTitles: $0.key.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }, sharedEventCount: $0.value) }
            .sorted {
                if $0.sharedEventCount != $1.sharedEventCount {
                    return $0.sharedEventCount > $1.sharedEventCount
                }
                return $0.calendarTitles.joined() < $1.calendarTitles.joined()
            }
    }

    /// Identity of an *occurrence*, independent of which calendar delivered it.
    ///
    /// All-day events are keyed by day rather than by instant: calendars disagree about the
    /// time zone of a whole-day event (several of these are stored as UTC, the rest local),
    /// so the same holiday can arrive with start times hours apart and would otherwise not
    /// be recognised as the same thing.
    private nonisolated static func occurrenceKey(_ item: AgendaItem, calendar: Calendar) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard item.isAllDay else {
            return "\(title)|\(item.start.timeIntervalSince1970)|\(item.end.timeIntervalSince1970)|timed"
        }
        let first = calendar.startOfDay(for: item.start)
        let last = calendar.startOfDay(for: item.end)
        return "\(title)|\(first.timeIntervalSince1970)|\(last.timeIntervalSince1970)|allday"
    }

    /// Group items by day, sorted; within a day, all-day events first, then by time.
    ///
    /// Each item is first expanded across every day it covers, so a multi-day event shows
    /// up under each of those days instead of only the one it began on.
    private static func group(_ items: [AgendaItem],
                              window: ClosedRange<Date>,
                              calendar: Calendar) -> [AgendaDay] {
        let expanded = items.flatMap { $0.perDayEntries(clippedTo: window, calendar: calendar) }
        let byDay = Dictionary(grouping: expanded) { $0.day }
        return byDay.keys.sorted().map { key in
            let sorted = byDay[key, default: []].sorted { lhs, rhs in
                if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay } // all-day first
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return AgendaDay(date: key, items: sorted)
        }
    }

    /// Ticked calendars that are feeding the board the same events, worst first.
    var calendarOverlaps: [CalendarOverlap] {
        Self.overlaps(in: days.flatMap(\.items), calendar: .current)
    }

    /// The calendars on this Mac grouped by the account they come from.
    ///
    /// The picker used to be a flat list of titles, which made this Mac's two calendars both
    /// named "US Holidays" impossible to tell apart — you could not pick between them
    /// because nothing on screen distinguished them.
    var calendarsByAccount: [CalendarAccountGroup] {
        let grouped = Dictionary(grouping: eventCalendars) { $0.source?.title ?? "Other" }
        return grouped.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { CalendarAccountGroup(account: $0, calendars: grouped[$0] ?? []) }
    }

    /// Untick everything, leaving an explicit empty choice rather than "never chose".
    func deselectAllCalendars() {
        write([])
        loadEvents()
    }

    /// Convert an `EKCalendar`'s `cgColor` into a SwiftUI `Color`, falling back to the accent.
    func color(for cgColor: CGColor?) -> Color {
        guard let cgColor else { return .accentColor }
        return Color(cgColor: cgColor)
    }

    // MARK: Notifications

    private func observeStoreChanges() {
        guard storeChangedObserver == nil else { return }
        storeChangedObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Re-read the calendars, not just the events. This notification also fires
                // when an account is added or re-added, which is the moment every calendar
                // identifier is reissued — so it is exactly when the stored selection needs
                // re-pointing. Reloading only the events would leave the board filtering
                // against a stale calendar list until it was next launched.
                self?.refreshCalendarsIfAuthorized()
                self?.loadEvents()
            }
        }
    }
}

// MARK: - Snapshot models

/// A set of calendars that are delivering the same events to the board.
struct CalendarOverlap: Identifiable, Equatable {
    let calendarTitles: [String]
    /// How many distinct occurrences arrived from more than one of them.
    let sharedEventCount: Int
    var id: String { calendarTitles.joined(separator: "\u{1F}") }
}

/// The calendars belonging to one account, for the Settings picker.
struct CalendarAccountGroup: Identifiable {
    let account: String
    let calendars: [EKCalendar]
    var id: String { account }
}

/// A single event flattened off EventKit so the views hold no live `EKEvent`/store references.
///
/// One of these is an event *on a given day*, not an event: an item that spans several days
/// is repeated, once per day it covers, so it appears under each of them.
struct AgendaItem: Identifiable {
    /// Identifies the event itself. Shared by every day of a multi-day run.
    let eventID: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    let cgColor: CGColor?
    /// The day this entry is filed under — midnight, local time. Not necessarily `start`'s
    /// day, which is why grouping keys off this rather than recomputing it.
    let day: Date
    /// Set on every day of a run except the first. The views use it to drop a start time
    /// that would be a lie: the event did not start today.
    let continuesFromPreviousDay: Bool
    /// Set on every day except the last, so a view can say the run is not over.
    let continuesIntoNextDay: Bool

    /// Unique per day, as `ForEach` requires: the same event on three days is three rows.
    var id: String { "\(eventID)#\(day.timeIntervalSince1970)" }

    @MainActor
    init?(event: EKEvent) {
        guard let start = event.startDate else { return nil }
        self.start = start
        self.end = event.endDate ?? start
        self.isAllDay = event.isAllDay
        let rawTitle = event.title ?? ""
        self.title = rawTitle.isEmpty ? "(No title)" : rawTitle
        self.calendarTitle = event.calendar?.title ?? ""
        self.cgColor = event.calendar?.cgColor
        // Disambiguate recurring occurrences by folding the start time into the identity.
        let base = event.eventIdentifier ?? UUID().uuidString
        self.eventID = "\(base)@\(start.timeIntervalSince1970)"
        self.day = Calendar.current.startOfDay(for: start)
        self.continuesFromPreviousDay = false
        self.continuesIntoNextDay = false
    }

    /// Memberwise, for the day-expansion below and for tests.
    init(eventID: String,
         title: String,
         start: Date,
         end: Date,
         isAllDay: Bool = false,
         calendarTitle: String = "",
         cgColor: CGColor? = nil,
         day: Date,
         continuesFromPreviousDay: Bool = false,
         continuesIntoNextDay: Bool = false) {
        self.eventID = eventID
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendarTitle = calendarTitle
        self.cgColor = cgColor
        self.day = day
        self.continuesFromPreviousDay = continuesFromPreviousDay
        self.continuesIntoNextDay = continuesIntoNextDay
    }

    /// This event as one entry per day it covers, clipped to the fetched window.
    ///
    /// The continuation flags compare against the event's true bounds rather than the
    /// clipped list, so a holiday that started before the window still reads as already
    /// running on the first day shown.
    func perDayEntries(clippedTo window: ClosedRange<Date>, calendar: Calendar) -> [AgendaItem] {
        let days = AgendaSpan.days(start: start, end: end, clippedTo: window, calendar: calendar)
        guard days.count > 1 else { return days.isEmpty ? [] : [self] }

        let (first, last) = AgendaSpan.bounds(start: start, end: end, calendar: calendar)
        return days.map { day in
            AgendaItem(eventID: eventID,
                       title: title,
                       start: start,
                       end: end,
                       isAllDay: isAllDay,
                       calendarTitle: calendarTitle,
                       cgColor: cgColor,
                       day: day,
                       continuesFromPreviousDay: day > first,
                       continuesIntoNextDay: day < last)
        }
    }
}

/// Events for one calendar day, ready to render as a section.
struct AgendaDay: Identifiable {
    let date: Date
    let items: [AgendaItem]
    var id: Date { date }
}

import Foundation

/// Which calendar days an event occupies, kept out of the view and off EventKit so it can
/// be tested directly.
///
/// The awkward part is the end boundary. iCal's `DTEND` is *exclusive*, so a meeting that
/// runs 22:00–00:00 and an all-day event that ends at midnight both report an end date
/// that lands on the following day without actually touching it. Filing them under that
/// day put a phantom entry on tomorrow's agenda, which is worse than the missing-day
/// problem this type exists to fix.
public enum AgendaSpan {
    /// The first and last day the event actually appears on.
    ///
    /// An end that falls exactly on midnight belongs to the day before it, provided the
    /// event covers more than one day — a zero-length event pinned at midnight still has
    /// to appear somewhere.
    public static func bounds(start: Date, end: Date, calendar: Calendar) -> (first: Date, last: Date) {
        let first = calendar.startOfDay(for: start)
        // A malformed event with its end before its start would otherwise produce a range
        // that walks backwards forever.
        let finish = max(end, start)
        var last = calendar.startOfDay(for: finish)
        if last > first, finish == last {
            last = calendar.date(byAdding: .day, value: -1, to: last) ?? first
        }
        return (first, max(first, last))
    }

    /// Every day from `bounds`, clipped to the window the events were fetched over.
    ///
    /// Clipping matters because an event can easily outrun the fetch window in both
    /// directions — a week-long holiday that began before the lookback, a term that ends
    /// after the horizon — and a day outside the window has no section to sit in.
    public static func days(start: Date,
                            end: Date,
                            clippedTo window: ClosedRange<Date>,
                            calendar: Calendar) -> [Date] {
        let (first, last) = bounds(start: start, end: end, calendar: calendar)
        let lower = max(first, calendar.startOfDay(for: window.lowerBound))
        let upper = min(last, calendar.startOfDay(for: window.upperBound))
        guard lower <= upper else { return [] }

        var days: [Date] = []
        var cursor = lower
        // `byAdding:` rather than a stride over time intervals: a DST transition makes a
        // day 23 or 25 hours long, and stepping by 86400 drifts onto the wrong date.
        while cursor <= upper, let next = calendar.date(byAdding: .day, value: 1, to: cursor) {
            days.append(cursor)
            cursor = next
        }
        return days
    }
}

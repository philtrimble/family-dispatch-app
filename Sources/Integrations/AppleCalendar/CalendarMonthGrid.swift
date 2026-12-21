import Foundation

/// Week/day arithmetic for the month-grid calendar, kept out of the view so it can be
/// tested. Date math around week starts and DST is exactly where an off-by-one hides.
public enum CalendarMonthGrid {
    /// Rows of seven days, starting with the week that contains `today`.
    ///
    /// Starts at the current week rather than the first of the month: this is a kitchen
    /// board, where the useful question is "what's coming up", not "what did the whole of
    /// last month look like". Weeks run forward from there for as many rows as fit.
    public static func weeks(containing today: Date,
                             count: Int,
                             firstWeekday: Int,
                             calendar: Calendar) -> [[Date]] {
        guard count > 0 else { return [] }
        var calendar = calendar
        calendar.firstWeekday = min(max(firstWeekday, 1), 7)

        let start = startOfWeek(for: today, calendar: calendar)
        return (0..<count).compactMap { row -> [Date]? in
            guard let weekStart = calendar.date(byAdding: .day, value: row * 7, to: start) else {
                return nil
            }
            // `byAdding` rather than a stride on time intervals, so DST transitions don't
            // shift a day into its neighbor.
            return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
        }
    }

    public static func startOfWeek(for date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }

    /// Weekday initials in display order, e.g. S M T W T F S for a Sunday start.
    public static func weekdaySymbols(firstWeekday: Int, calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return [] }
        let offset = min(max(firstWeekday, 1), 7) - 1
        return Array(symbols[offset...] + symbols[..<offset])
    }
}

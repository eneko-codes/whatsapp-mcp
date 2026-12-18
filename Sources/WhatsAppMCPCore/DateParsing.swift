import Foundation

public struct ParsedDate: Sendable, Equatable {
    public let date: Date
    public let end: Date

    public init(date: Date, end: Date) {
        self.date = date
        self.end = end
    }
}

public enum DateParsing {

    public static let acceptedForms = """
        - 2026-08-12                  a whole day, local time
        - 2026-08-12T09:00            local time
        - 2026-08-12T09:00:00+02:00   explicit offset
        """

    public static func parse(_ raw: String, argument: String, calendar: Calendar) throws
        -> ParsedDate
    {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if let components = dayComponents(text) {
            var noon = components
            noon.hour = 12
            guard let day = existing(noon, calendar: calendar),
                let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))
            else { throw ToolError.badDate(argument: argument, value: text) }
            return ParsedDate(
                date: calendar.startOfDay(for: day), end: calendar.startOfDay(for: next))
        }

        if let local = localComponents(text) {
            guard let moment = existing(local.components, calendar: calendar) else {
                throw ToolError.badDate(argument: argument, value: text)
            }
            return ParsedDate(
                date: moment, end: moment.addingTimeInterval(local.hasSeconds ? 1 : 60))
        }

        let optionSets: [(options: ISO8601DateFormatter.Options, unit: TimeInterval)] = [
            ([.withInternetDateTime], 1),
            ([.withInternetDateTime, .withFractionalSeconds], 0.001),
        ]
        for (options, unit) in optionSets {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let moment = formatter.date(from: text), namesARealDay(text) {
                return ParsedDate(date: moment, end: moment.addingTimeInterval(unit))
            }
        }

        throw ToolError.badDate(argument: argument, value: text)
    }

    private static func existing(_ components: DateComponents, calendar: Calendar) -> Date? {
        guard let date = calendar.date(from: components) else { return nil }
        let found = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let written: [(Int?, Int?)] = [
            (components.year, found.year), (components.month, found.month),
            (components.day, found.day), (components.hour, found.hour),
            (components.minute, found.minute), (components.second, found.second),
        ]
        return written.allSatisfy { asked, got in asked == nil || asked == got } ? date : nil
    }

    private static func sameDay(_ date: Date, _ components: DateComponents, _ calendar: Calendar)
        -> Bool
    {
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == components.year && back.month == components.month
            && back.day == components.day
    }

    private static func namesARealDay(_ text: String) -> Bool {
        guard text.count >= 10, let components = dayComponents(String(text.prefix(10))) else {
            return false
        }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let day = utc.date(from: components) else { return false }
        return sameDay(day, components, utc)
    }

    private static func dayComponents(_ text: String) -> DateComponents? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
            (1900...2200).contains(year), (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        return DateComponents(year: year, month: month, day: day)
    }

    private static func localComponents(_ text: String)
        -> (components: DateComponents, hasSeconds: Bool)?
    {
        let halves = text.split(separator: "T", omittingEmptySubsequences: false)
        guard halves.count == 2, var day = dayComponents(String(halves[0])) else { return nil }

        let time = halves[1]
        guard !time.contains("Z"), !time.contains("+"), time.filter({ $0 == "-" }).isEmpty
        else { return nil }

        let pieces = time.split(separator: ":")
        guard (2...3).contains(pieces.count), pieces.allSatisfy({ $0.count == 2 }),
            let hour = Int(pieces[0]), let minute = Int(pieces[1]),
            (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        let second = pieces.count == 3 ? Int(pieces[2]) : 0
        guard let second, (0...59).contains(second) else { return nil }

        day.hour = hour
        day.minute = minute
        day.second = second
        return (day, pieces.count == 3)
    }


    public static func roundTrip(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        if isAmbiguousLocalTime(date, calendar: calendar) {
            return String(
                format: "%04d-%02d-%02dT%02d:%02d:%02d%@", parts.year ?? 0, parts.month ?? 0,
                parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0,
                offsetText(date, calendar: calendar))
        }
        return String(
            format: "%04d-%02d-%02dT%02d:%02d", parts.year ?? 0, parts.month ?? 0,
            parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }

    static func isAmbiguousLocalTime(_ date: Date, calendar: Calendar) -> Bool {
        let zone = calendar.timeZone
        func wallClock(_ moment: Date) -> DateComponents {
            calendar.dateComponents([.year, .month, .day, .hour, .minute], from: moment)
        }
        let here = wallClock(date)
        let current = zone.secondsFromGMT(for: date)
        let offsets = Set([
            zone.secondsFromGMT(for: date.addingTimeInterval(-86_400)),
            zone.secondsFromGMT(for: date.addingTimeInterval(86_400)), current,
        ])
        for offset in offsets where offset != current {
            let other = date.addingTimeInterval(TimeInterval(current - offset))
            if zone.secondsFromGMT(for: other) == offset, wallClock(other) == here { return true }
        }
        return false
    }

    static func offsetText(_ date: Date, calendar: Calendar) -> String {
        let seconds = calendar.timeZone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let magnitude = abs(seconds)
        return String(format: "%@%02d:%02d", sign, magnitude / 3600, (magnitude % 3600) / 60)
    }
}

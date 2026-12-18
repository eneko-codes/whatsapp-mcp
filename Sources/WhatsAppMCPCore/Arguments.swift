import Foundation

public final class Arguments {
    private let values: [String: Value]
    private let calendar: Calendar

    public private(set) var notices: [String] = []

    public init(_ values: [String: Value]?, calendar: Calendar) {
        self.values = values ?? [:]
        self.calendar = calendar
    }

    public func refuseUnknown(tool: String, allowed: [String]) throws {
        guard let stray = values.keys.sorted().first(where: { !allowed.contains($0) }) else {
            return
        }
        throw ToolError.unknownArgument(name: stray, tool: tool, allowed: allowed.sorted())
    }

    public func isGiven(_ name: String) -> Bool { given(name) != nil }

    private func given(_ name: String) -> Value? {
        guard let raw = values[name], !raw.isNull else { return nil }
        return raw
    }


    public func requiredString(_ name: String) throws -> String {
        guard let text = try optionalString(name) else {
            throw ToolError.missingArgument(name)
        }
        return text
    }

    public func optionalString(_ name: String) throws -> String? {
        guard let raw = given(name) else { return nil }
        guard let text = raw.stringValue else {
            throw ToolError.badArgument(name: name, reason: "text was expected")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func stringArray(_ name: String) throws -> [String] {
        guard let raw = given(name) else { return [] }
        if let single = raw.stringValue {
            let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [trimmed]
        }
        guard let entries = raw.arrayValue, entries.allSatisfy({ $0.stringValue != nil }) else {
            throw ToolError.badArgument(name: name, reason: "an array of strings was expected")
        }
        return entries.compactMap(\.stringValue)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }


    public func bool(_ name: String, default fallback: Bool = false) throws -> Bool {
        try optionalBool(name) ?? fallback
    }

    public func optionalBool(_ name: String) throws -> Bool? {
        guard let raw = given(name) else { return nil }
        guard let flag = raw.boolValue else {
            throw ToolError.badArgument(name: name, reason: "true or false was expected")
        }
        return flag
    }


    private func wholeNumber(_ name: String) throws -> Int? {
        guard let raw = given(name) else { return nil }
        guard let number = raw.intValue else {
            throw ToolError.badArgument(name: name, reason: "a whole number was expected")
        }
        return number
    }

    public func optionalIdentifier(_ name: String, in range: ClosedRange<Int>) throws -> Int64? {
        guard let raw = given(name) else { return nil }
        guard let number = raw.intValue, range.contains(number) else {
            throw ToolError.badArgument(
                name: name,
                reason:
                    "an id, a whole number from \(range.lowerBound) to \(range.upperBound), was expected")
        }
        return Int64(number)
    }

    public func requiredIdentifier(_ name: String, in range: ClosedRange<Int>) throws -> Int64 {
        guard let number = try optionalIdentifier(name, in: range) else {
            throw ToolError.missingArgument(name)
        }
        return number
    }

    public func identifiers(
        _ name: String, in range: ClosedRange<Int>, count: ClosedRange<Int>
    ) throws -> [Int64] {
        guard let raw = given(name) else { throw ToolError.missingArgument(name) }
        guard let entries = raw.arrayValue else {
            throw ToolError.badArgument(
                name: name, reason: "a list of ids was expected, written as an array")
        }
        guard count.contains(entries.count) else {
            throw ToolError.badArgument(
                name: name,
                reason: "\(entries.count) ids were given; from \(count.lowerBound) to "
                    + "\(count.upperBound) are allowed in one call")
        }
        var seen = Set<Int64>()
        return try entries.compactMap { entry in
            guard let number = entry.intValue, range.contains(number) else {
                throw ToolError.badArgument(
                    name: name,
                    reason: "a list of ids, each a whole number from \(range.lowerBound) to "
                        + "\(range.upperBound), was expected")
            }
            return seen.insert(Int64(number)).inserted ? Int64(number) : nil
        }
    }

    public func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws
        -> Int
    {
        guard let number = try wholeNumber(name) else { return fallback }
        return ToolStandard.clamp(number, to: range, argument: name, notices: &notices)
    }

    public func page(defaultLimit: Int, limits: ClosedRange<Int>) throws -> (limit: Int, offset: Int) {
        (
            try int("limit", default: defaultLimit, in: limits),
            try int("offset", default: 0, in: Configuration.offsetRange)
        )
    }

    public func window() throws -> (characterOffset: Int, maxCharacters: Int) {
        (
            try int("character_offset", default: 0, in: Configuration.offsetRange),
            try int(
                "max_characters", default: Configuration.defaultMaxCharacters,
                in: Configuration.maxCharactersRange)
        )
    }


    public func optionalDate(_ name: String) throws -> ParsedDate? {
        guard let raw = try optionalString(name) else { return nil }
        return try DateParsing.parse(raw, argument: name, calendar: calendar)
    }

    public func dateRange() throws -> (from: Date?, before: Date?) {
        let from = try optionalDate("from_date")
        let to = try optionalDate("to_date")
        if let from, let to, to.end <= from.date { throw ToolError.rangeInverted }
        return (from?.date, to?.end)
    }


    public func mediaKinds(_ name: String) throws -> [MediaKind] {
        try stringArray(name).map { raw in
            guard let kind = MediaKind(rawValue: raw.lowercased()) else {
                throw ToolError.badArgument(
                    name: name,
                    reason:
                        "\"\(ToolStandard.echo(raw))\" is not a media kind; expected one of "
                        + MediaKind.allCases.map(\.rawValue).joined(separator: ", "))
            }
            return kind
        }
    }

    public func chatKinds(_ name: String) throws -> [ChatKind] {
        try stringArray(name).map { raw in
            guard let kind = ChatKind(rawValue: raw.lowercased()), kind != .unknown else {
                throw ToolError.badArgument(
                    name: name,
                    reason:
                        "\"\(ToolStandard.echo(raw))\" is not a chat kind; expected one of "
                        + ChatKind.allCases.filter { $0 != .unknown }.map(\.rawValue)
                        .joined(separator: ", "))
            }
            return kind
        }
    }

    public func newestFirst() throws -> Bool {
        guard let raw = try optionalString("order") else { return true }
        switch raw.lowercased() {
        case "newest": return true
        case "oldest": return false
        default:
            throw ToolError.badArgument(
                name: "order",
                reason: "expected \"newest\" or \"oldest\", got \"\(ToolStandard.echo(raw))\"")
        }
    }
}

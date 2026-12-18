import Foundation

struct ObjectNames: Sendable {
    let calendar: Calendar

    static func readable(_ name: String, fallback: String) -> String {
        let trimmed = name.displaySafe.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !looksLikeAddress(trimmed) else { return fallback }
        return trimmed
    }

    static func looksLikeAddress(_ text: String) -> Bool {
        if text.contains("@") { return true }
        let digits = text.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        let separators = CharacterSet(charactersIn: "+-().· \u{A0}")
        let others = text.unicodeScalars.filter {
            !CharacterSet.decimalDigits.contains($0) && !separators.contains($0)
        }
        return digits >= 5 && others.isEmpty
    }

    func chat(_ chat: Chat) -> TouchedObject {
        TouchedObject(
            name: Self.readable(chat.name, fallback: "\(chat.kind.rawValue) chat"),
            identifier: String(chat.id))
    }

    func message(_ message: Message) -> TouchedObject {
        TouchedObject(
            name: Self.messageName(
                kind: Self.kindName(of: message.body), chatName: message.chatName,
                date: message.date, calendar: calendar),
            identifier: String(message.id))
    }

    func attachment(_ message: Message) -> TouchedObject { self.message(message) }

    func call(_ call: CallEvent) -> TouchedObject {
        var kind = call.video == true ? "video call" : "voice call"
        if let incoming = call.incoming { kind = (incoming ? "incoming " : "outgoing ") + kind }
        let when = call.date.map { ", " + DateParsing.roundTrip($0, calendar: calendar) } ?? ""
        return TouchedObject(name: kind + when, identifier: String(call.id))
    }

    func label(_ label: Label) -> TouchedObject {
        TouchedObject(
            name: Self.readable(label.name ?? "", fallback: "unnamed label"),
            identifier: String(label.id))
    }

    func person(_ entry: AddressBookEntry) -> TouchedObject {
        TouchedObject(
            name: Self.readable(
                entry.fullName ?? entry.businessName ?? "", fallback: "address book entry"),
            identifier: String(entry.id))
    }

    func channel(_ channel: Channel) -> TouchedObject {
        TouchedObject(name: Self.readable(channel.name ?? "", fallback: "channel"))
    }

    func database(_ database: AllowedDatabase) -> TouchedObject {
        TouchedObject(name: database.rawValue)
    }

    static func messageName(kind: String, chatName: String, date: Date, calendar: Calendar) -> String {
        "\(kind) in \(readable(chatName, fallback: "a chat")), \(DateParsing.roundTrip(date, calendar: calendar))"
    }

    static func kindName(of body: MessageBody) -> String {
        switch body {
        case .text: "text message"
        case .attachment(let attachment): MediaKind(attachment.kind).rawValue
        case .location: "location"
        case .contactCard: "contact card"
        case .link: "link"
        case .groupEvent: "group event"
        case .deletedForEveryone: "deleted message"
        case .other: "message"
        }
    }
}

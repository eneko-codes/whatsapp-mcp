import Foundation

public struct Reaction: Sendable, Equatable {
    public let emoji: String
    public let reactor: Identity?
    public let date: Date?

    public init(emoji: String, reactor: Identity?, date: Date?) {
        self.emoji = emoji.displaySafe
        self.reactor = reactor
        self.date = date
    }
}

public struct Quote: Sendable, Equatable {
    public let stanzaID: String
    public let localMessageID: Int64?
    public let quotedIsFromMe: Bool?
    public let author: Identity?
    public let text: String?

    public init(
        stanzaID: String, localMessageID: Int64? = nil, quotedIsFromMe: Bool? = nil,
        author: Identity? = nil, text: String? = nil
    ) {
        self.stanzaID = stanzaID
        self.localMessageID = localMessageID
        self.quotedIsFromMe = quotedIsFromMe
        self.author = author
        self.text = text?.displaySafe
    }
}

enum MessageExtras {

    static func reactions(in receipt: Data?, resolve: (String) -> Identity) -> [Reaction] {
        guard let receipt else { return [] }
        var found: [Reaction] = []
        for entry in ProtobufWire.fields(receipt) where entry.number == 7 {
            guard let wrapped = entry.bytes else { continue }
            for shape in ProtobufWire.fields(wrapped) {
                guard let body = shape.bytes else { continue }
                let fields = ProtobufWire.fields(body)
                func string(_ number: Int) -> String? {
                    fields.first { $0.number == number }?.string
                }
                func integer(_ number: Int) -> UInt64? {
                    fields.first { $0.number == number }?.integer
                }
                let reactor: String?
                let emoji: String?
                let milliseconds: UInt64?
                switch shape.number {
                case 1:
                    reactor = string(2)
                    emoji = string(3)
                    milliseconds = integer(4)
                case 2:
                    reactor = nil
                    emoji = string(2)
                    milliseconds = integer(3)
                default:
                    continue
                }
                guard let emoji, isReactionEmoji(emoji) else { continue }
                found.append(
                    Reaction(
                        emoji: emoji,
                        reactor: reactor.flatMap { $0.contains("@") ? resolve($0) : nil },
                        date: milliseconds.flatMap(date(milliseconds:))))
            }
        }
        return found.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    private static func isReactionEmoji(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 32 else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x7F || scalar.properties.isEmoji
        } && text.unicodeScalars.contains { $0.value > 0x7F }
    }

    private static func date(milliseconds: UInt64) -> Date? {
        let seconds = Double(milliseconds) / 1000
        guard seconds > 1_230_000_000, seconds < Date().timeIntervalSince1970 + 86_400 else {
            return nil
        }
        return Date(timeIntervalSince1970: seconds)
    }

    struct RawQuote: Equatable {
        let stanzaID: String
        let participant: String?
        let text: String?
    }

    static func quote(in metadata: Data?) -> RawQuote? {
        guard let metadata else { return nil }
        let fields = ProtobufWire.fields(metadata)
        guard let stanza = fields.first(where: { $0.number == 5 })?.string,
            isStanzaID(stanza)
        else { return nil }
        let participant = fields.first { $0.number == 6 }?.string
        let text = fields.first { $0.number == 19 }?.bytes
            .flatMap { ProtobufWire.fields($0).first { $0.number == 1 }?.string }
        return RawQuote(
            stanzaID: stanza,
            participant: participant.flatMap { $0.contains("@") ? $0 : nil },
            text: text.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func isStanzaID(_ text: String) -> Bool {
        (10...64).contains(text.utf8.count)
            && text.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            }
    }
}

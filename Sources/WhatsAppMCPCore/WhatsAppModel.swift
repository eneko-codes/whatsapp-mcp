import Foundation

public enum MessageTypeCode {
    public static let text = 0
    public static let image = 1
    public static let video = 2
    public static let audio = 3
    public static let contact = 4
    public static let location = 5
    public static let groupEvent = 6
    public static let link = 7
    public static let document = 8
    public static let groupEventAlternate = 10
    public static let gif = 11
    public static let deletedForEveryone = 14
    public static let sticker = 15

    public static let groupEventCodes: Set<Int> = [groupEvent, groupEventAlternate]
}

public enum ChatKind: String, Sendable, Equatable, CaseIterable {
    case individual
    case group
    case broadcast
    case status
    case unknown

    public init(sessionTypeCode: Int) {
        switch sessionTypeCode {
        case 0: self = .individual
        case 1: self = .group
        case 2: self = .broadcast
        case 3: self = .status
        default: self = .unknown
        }
    }
}


public enum IdentityKind: String, Sendable, Equatable {
    case phone
    case lid
    case group
    case broadcast
    case other

    public init(jid: String) {
        switch jid.split(separator: "@").last.map(String.init) {
        case "s.whatsapp.net": self = .phone
        case "lid": self = .lid
        case "g.us": self = .group
        case "broadcast": self = .broadcast
        default: self = .other
        }
    }
}

public struct Identity: Sendable, Equatable {
    public let jid: String
    public let displayName: String
    public let kind: IdentityKind
    public let profilePicturePath: String?

    public init(jid: String, displayName: String, profilePicturePath: String? = nil) {
        self.jid = jid
        self.displayName = displayName.displaySafe
        self.kind = IdentityKind(jid: jid)
        self.profilePicturePath = profilePicturePath
    }
}


public struct Chat: Sendable, Equatable {
    public let id: Int64
    public let jid: String
    public let name: String
    public let kind: ChatKind
    public let isArchived: Bool
    public let isHidden: Bool?
    public let unreadCount: Int
    public let messageCount: Int
    public let lastMessageDate: Date?
    public let isPinned: Bool

    public init(
        id: Int64, jid: String, name: String, kind: ChatKind, isArchived: Bool,
        isHidden: Bool? = nil, unreadCount: Int, messageCount: Int, lastMessageDate: Date?,
        isPinned: Bool = false
    ) {
        self.id = id
        self.jid = jid
        self.name = name.displaySafe
        self.kind = kind
        self.isArchived = isArchived
        self.isHidden = isHidden
        self.unreadCount = unreadCount
        self.messageCount = messageCount
        self.lastMessageDate = lastMessageDate
        self.isPinned = isPinned
    }
}


public enum AttachmentKind: String, Sendable, Equatable, CaseIterable {
    case photo
    case video
    case gif
    case sticker
    case voiceNote
    case audioFile
    case document

    public init?(typeCode: Int, mediaOrigin: Int?) {
        switch typeCode {
        case MessageTypeCode.image: self = .photo
        case MessageTypeCode.video: self = .video
        case MessageTypeCode.gif: self = .gif
        case MessageTypeCode.sticker: self = .sticker
        case MessageTypeCode.document: self = .document
        case MessageTypeCode.audio: self = mediaOrigin == 1 ? .voiceNote : .audioFile
        default: return nil
        }
    }

    public var hasDuration: Bool {
        switch self {
        case .video, .gif, .voiceNote, .audioFile: return true
        case .photo, .sticker, .document: return false
        }
    }

    public var label: String {
        switch self {
        case .photo: return "photo"
        case .video: return "video"
        case .gif: return "gif"
        case .sticker: return "sticker"
        case .voiceNote: return "voice note"
        case .audioFile: return "audio"
        case .document: return "document"
        }
    }
}

public struct Attachment: Sendable, Equatable {
    public let kind: AttachmentKind
    public let localPath: String?
    public let fileSize: Int64?
    public let duration: Int?
    public let title: String?
    public let author: String?
    public let remoteURL: String?

    public init(
        kind: AttachmentKind, localPath: String?, fileSize: Int64?, duration: Int?,
        title: String?, author: String? = nil, remoteURL: String? = nil
    ) {
        self.kind = kind
        self.localPath = localPath
        self.fileSize = fileSize
        self.duration = duration
        self.title = title?.displaySafe
        self.author = author?.displaySafe
        self.remoteURL = remoteURL
    }
}

public enum MediaKind: String, Sendable, Equatable, CaseIterable {
    case photo
    case video
    case gif
    case sticker
    case voiceNote = "voice_note"
    case audioFile = "audio"
    case document
    case location
    case contactCard = "contact"

    public init(_ attachment: AttachmentKind) {
        switch attachment {
        case .photo: self = .photo
        case .video: self = .video
        case .gif: self = .gif
        case .sticker: self = .sticker
        case .voiceNote: self = .voiceNote
        case .audioFile: self = .audioFile
        case .document: self = .document
        }
    }
}


public struct Coordinates: Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public init?(latitude: Double?, longitude: Double?, typeCode: Int) {
        guard typeCode == MessageTypeCode.location,
            let latitude, let longitude,
            latitude != 0 || longitude != 0,
            (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    public var description: String {
        "\(String(format: "%.6f", latitude)), \(String(format: "%.6f", longitude))"
    }
}

public struct ContactCard: Sendable, Equatable {
    public let name: String?
    public let vcard: String?

    public init?(name: String?, vcard: String?, typeCode: Int) {
        guard typeCode == MessageTypeCode.contact else { return nil }
        self.name = name?.displaySafe
        self.vcard = vcard
    }
}

public struct LinkPreview: Sendable, Equatable {
    public let url: String?
    public let title: String?
    public let summary: String?

    public init(url: String?, title: String?, summary: String?) {
        self.url = url
        self.title = title?.displaySafe
        self.summary = summary?.displaySafe
    }

    public var isEmpty: Bool { url == nil && title == nil && summary == nil }
}

public struct GroupEvent: Sendable, Equatable {
    public let code: Int?
    public let actor: Identity
    public let subject: Identity?

    public init(code: Int?, actor: Identity, subject: Identity?) {
        self.code = code
        self.actor = actor
        self.subject = subject
    }
}

public enum MessageBody: Sendable, Equatable {
    case text
    case attachment(Attachment)
    case location(Coordinates)
    case contactCard(ContactCard)
    case link(LinkPreview)
    case groupEvent(GroupEvent)
    case deletedForEveryone
    case other(typeCode: Int)
}

public struct DeliveryState: Sendable, Equatable {
    public let rawCode: Int
    public let errorCode: Int?

    public init(rawCode: Int, errorCode: Int?) {
        self.rawCode = rawCode
        self.errorCode = (errorCode == 0) ? nil : errorCode
    }
}

public struct Mention: Sendable, Equatable {
    public let jid: String
    public let name: String?

    public init(digits: String, name: String?) {
        self.jid = "\(digits)@lid"
        self.name = name?.displaySafe
    }
}

public struct Message: Sendable, Equatable {
    public let id: Int64
    public let chatID: Int64
    public let chatName: String
    public let date: Date
    public let sentDate: Date?
    public let isFromMe: Bool
    public let sender: Identity?
    public let isStarred: Bool
    public let delivery: DeliveryState
    public let body: MessageBody
    public let text: String?
    public let mentions: [Mention]
    public let quote: Quote?
    public let reactions: [Reaction]

    public init(
        id: Int64, chatID: Int64, chatName: String, date: Date, sentDate: Date? = nil,
        isFromMe: Bool, sender: Identity?, isStarred: Bool = false,
        delivery: DeliveryState = DeliveryState(rawCode: 0, errorCode: nil),
        body: MessageBody, text: String? = nil, mentions: [Mention] = [],
        quote: Quote? = nil, reactions: [Reaction] = []
    ) {
        self.id = id
        self.chatID = chatID
        self.chatName = chatName.displaySafe
        self.date = date
        self.sentDate = sentDate
        self.isFromMe = isFromMe
        self.sender = sender
        self.isStarred = isStarred
        self.delivery = delivery
        self.body = body
        self.text = text
        self.mentions = mentions
        self.quote = quote
        self.reactions = reactions
    }

    func replacing(sender: Identity?, quote: Quote?, reactions: [Reaction]) -> Message {
        Message(
            id: id, chatID: chatID, chatName: chatName, date: date, sentDate: sentDate,
            isFromMe: isFromMe, sender: sender, isStarred: isStarred, delivery: delivery,
            body: body, text: text, mentions: mentions, quote: quote, reactions: reactions)
    }
}

public struct MessagePage: Sendable, Equatable {
    public let rows: [Message]
    public let total: Int

    public init(rows: [Message], total: Int) {
        self.rows = rows
        self.total = total
    }
}


public struct GroupMember: Sendable, Equatable {
    public let identity: Identity
    public let isAdmin: Bool?
    public let isActive: Bool?

    public init(identity: Identity, isAdmin: Bool?, isActive: Bool?) {
        self.identity = identity
        self.isAdmin = isAdmin
        self.isActive = isActive
    }
}

public struct Group: Sendable, Equatable {
    public let creationDate: Date?
    public let creator: Identity?
    public let subjectChangedDate: Date?
    public let subjectChangedBy: Identity?
    public let pictureID: String?
    public let picturePath: String?
    public let members: [GroupMember]

    public init(
        creationDate: Date?, creator: Identity?, subjectChangedDate: Date?,
        subjectChangedBy: Identity?, pictureID: String?, picturePath: String? = nil,
        members: [GroupMember]
    ) {
        self.creationDate = creationDate
        self.creator = creator
        self.subjectChangedDate = subjectChangedDate
        self.subjectChangedBy = subjectChangedBy
        self.pictureID = pictureID
        self.picturePath = picturePath
        self.members = members
    }
}


public struct DatabaseInfo: Sendable, Equatable {
    public let path: String
    public let size: Int64?
    public let modified: Date?
    public let walBytes: Int64?
    public let absentOptionalTables: [String]
    public let chatCount: Int?
    public let messageCount: Int?

    public init(
        path: String, size: Int64?, modified: Date?, walBytes: Int64? = nil,
        absentOptionalTables: [String] = [], chatCount: Int?, messageCount: Int?
    ) {
        self.path = path
        self.size = size
        self.modified = modified
        self.walBytes = walBytes
        self.absentOptionalTables = absentOptionalTables
        self.chatCount = chatCount
        self.messageCount = messageCount
    }
}

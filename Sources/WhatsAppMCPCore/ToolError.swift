import Foundation

public enum ToolError: Error, Equatable {
    case storeUnavailable(StoreAvailability)
    case unknownTool(String)
    case unknownArgument(name: String, tool: String, allowed: [String])
    case timedOut(seconds: Int)
    case missingArgument(String)
    case badArgument(name: String, reason: String)
    case badDate(argument: String, value: String)
    case rangeInverted
    case chatNotFound(id: Int64)
    case messageNotFound(id: Int64)
    case notAGroup(id: Int64, kind: ChatKind)
    case storeFailure(String)
    /// macOS refused to open a file under WhatsApp's container; carries the path.
    case accessDenied(String)
    case databaseNotAllowed(String)
    case queryRefused(String)
    case explorerUnavailable
    case noAttachment(id: Int64)
    case mediaProblem(String)

    public var message: String {
        switch self {
        case .storeUnavailable(let availability):
            return Self.availabilityMessage(availability)

        case .unknownTool(let name):
            return "'\(ToolStandard.echo(name))' is not a tool of this server."

        case .unknownArgument(let name, let tool, let allowed):
            let takes =
                allowed.isEmpty ? "It takes no arguments." : "It takes: \(allowed.joined(separator: ", "))."
            return "'\(ToolStandard.echo(name))' is not an argument of \(tool). \(takes)"

        case .timedOut(let seconds):
            return """
                The call did not finish within \(seconds) seconds and was abandoned. This \
                server only reads, so nothing was changed.

                Ask for less: a narrower from_date and to_date, a filter, a lower limit, a \
                narrower first_page and last_page for a PDF, or a narrower whatsapp_query_db \
                statement. A transcription takes longer the longer the \
                recording is, and the recording cannot be cut from here: a voice note too long \
                to recognise inside this limit cannot be transcribed by this server.
                """

        case .missingArgument(let name):
            return "Missing required argument '\(name)'."

        case .badArgument(let name, let reason):
            return "Argument '\(name)' is not valid: \(reason)"

        case .badDate(let argument, let value):
            return """
                Argument '\(argument)' is not a date this server accepts: '\(ToolStandard.echo(value))'

                Use one of:
                \(DateParsing.acceptedForms)
                """

        case .rangeInverted:
            return "'to_date' is earlier than 'from_date'. Nothing can match a range that runs backwards."

        case .chatNotFound(let id):
            return """
                No chat exists with id \(id).

                Chat ids are row numbers in WhatsApp's local database, not WhatsApp
                addresses, and they are regenerated if WhatsApp is reinstalled. Call
                whatsapp_list_chats to get a current one rather than reusing an id from an earlier
                conversation.
                """

        case .messageNotFound(let id):
            return """
                No message exists with id \(id).

                Message ids are row numbers in WhatsApp's local database. Take one from
                the first column of whatsapp_get_chat, whatsapp_search or whatsapp_list_media rather than
                reusing an id from an earlier conversation — they are regenerated if
                WhatsApp is reinstalled.
                """

        case .notAGroup(let id, let kind):
            return """
                Chat \(id) is not a group: its kind is \(kind.rawValue).

                whatsapp_get_group only applies to groups. Call whatsapp_list_chats with
                kinds: ["group"] to find one.
                """

        case .storeFailure(let detail):
            return "WhatsApp's database returned an error: \(Self.clipped(detail))"

        case .accessDenied(let path):
            return Self.accessDeniedMessage(path)

        case .databaseNotAllowed(let name):
            return """
                '\(ToolStandard.echo(name))' is not a database this server reads.

                Choose one of: \(AllowedDatabase.allCases.map(\.rawValue).joined(separator: ", ")).
                The list is fixed on purpose: WhatsApp's container also holds encryption
                keys and other files that no tool here will open, whatever they are called.
                """

        case .queryRefused(let detail):
            return "whatsapp_query_db refused the statement: \(Self.clipped(detail))."

        case .noAttachment(let id):
            return """
                Message \(id) has no attachment file.

                Only photos, videos, GIFs, stickers, voice notes, audio files and documents
                have one. A shared location or contact card is read with whatsapp_get_message, which
                carries its whole content.
                """

        case .mediaProblem(let detail):
            return Self.clipped(detail)

        case .explorerUnavailable:
            return "The database tools are not configured in this server."
        }
    }

    /// Another program's text (SQLite's, ffmpeg's) can quote a statement or a path at any
    /// length; an error repeats only its start.
    static func clipped(_ detail: String) -> String {
        detail.count > Configuration.errorDetailWidth
            ? String(detail.prefix(Configuration.errorDetailWidth)) + "…" : detail
    }

    /// The fix for a refusal, in the order a person does it. The part about updates is not
    /// decoration: macOS ties the grant to the exact program, so every new build of this
    /// server is a program the old grant does not cover.
    static func accessDeniedMessage(_ path: String) -> String {
        """
        macOS refused access to WhatsApp's data folder:
          \(path)

        The file is there. On recent macOS versions another app's data needs Full Disk
        Access for the program that runs this server.

        To fix it:
          1. Open System Settings → Privacy & Security → Full Disk Access.
          2. Turn on (or add with +) the program that runs this server. Claude Desktop runs
             it through its own helper, so look for "whatsapp-mcp"; the exact path is on
             the `binary:` line of whatsapp_status. If something else starts it — Claude
             Code (its `claude` program) or a terminal — it is that program instead.
          3. Quit the app that starts the server (Claude Desktop, or the one in step 2)
             completely and open it again.

        A copy of this server signed ad hoc is a new program to macOS after every rebuild:
        the grant given to the old one does not carry over, so repeat this after every update.
        A copy signed with a stable certificate keeps its identity across rebuilds.
        """
    }

    static func availabilityMessage(_ availability: StoreAvailability) -> String {
        switch availability {
        case .ready:
            return "WhatsApp's chat database is readable."

        case .databaseMissing(let path):
            return """
                WhatsApp's chat database is not at:
                  \(path)

                macOS reports that nothing exists at that path — this is not a refusal. That
                happens when the Mac app has never been installed, or has never finished
                linking to a phone, or was removed. Open WhatsApp once and let it sync,
                then try again.
                """

        case .accessDenied(let path):
            return Self.accessDeniedMessage(path)

        case .databaseUnreadable(let path, let detail):
            return """
                WhatsApp's chat database could not be opened: \(Self.clipped(detail))

                  \(path)

                The file is opened read-only, which never blocks WhatsApp's own writes, so
                this is not a lock WhatsApp holds. macOS did not report a permission
                refusal, so check that the file is intact and that its -shm and -wal files,
                if present, are readable; if WhatsApp is mid-update, open it once and try
                again.
                """

        case .schemaUnexpected(let missingTables):
            return """
                WhatsApp's database opened, but it does not have the tables this server
                reads: \(missingTables.joined(separator: ", "))

                The layout is WhatsApp's own and undocumented, and it can change in any
                update. This message means it changed. The server refuses to guess rather
                than return plausible-looking nonsense.

                Nothing is wrong with your Mac and nothing needs granting. The fix is a
                new version of this server.
                """
        }
    }
}

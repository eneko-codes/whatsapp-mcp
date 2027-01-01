import Foundation
import Synchronization

public struct ToolReply: Sendable {
    public var text: String
    public var objects: [TouchedObject]
    public var count: Int?

    public init(_ text: String, objects: [TouchedObject], count: Int? = nil) {
        self.text = text
        self.objects = objects
        self.count = count
    }
}

final class Subject: Sendable {
    private let held = Mutex<[TouchedObject]>([])
    var objects: [TouchedObject] { held.withLock { $0 } }
    func set(_ objects: [TouchedObject]) { held.withLock { $0 = objects } }
}

public struct WhatsAppTools: ToolHandler {
    @TaskLocal static var subject: Subject?

    private let store: any WhatsAppStore
    private let explorer: (any DatabaseExplorer)?
    private let reader: (any DomainReader)?
    private let mediaFiles: MediaFiles?
    private let exporter: MediaExporter?
    private let calendar: Calendar
    private let format: Format
    private let timeout: Duration
    private let exportBudget: Duration

    public init(
        store: any WhatsAppStore, explorer: (any DatabaseExplorer)? = nil,
        reader: (any DomainReader)? = nil, mediaFiles: MediaFiles? = nil,
        exporter: MediaExporter? = nil, calendar: Calendar = .current,
        timeout: Duration = Configuration.callTimeout,
        exportBudget: Duration = Configuration.exportBudget
    ) {
        self.store = store
        self.explorer = explorer
        self.reader = reader
        self.mediaFiles = mediaFiles
        self.exporter = exporter
        self.calendar = calendar
        self.format = Format(calendar: calendar)
        self.timeout = timeout
        self.exportBudget = exportBudget
    }

    public func handle(_ parameters: ToolCall) async -> ToolOutput {
        let started = ContinuousClock.now
        let subject = Subject()
        let outcome = await Self.$subject.withValue(subject) {
            await Deadline.run(within: timeout) {
                do {
                    return Result<ToolReply, any Error>.success(try await contents(parameters))
                } catch {
                    return .failure(error)
                }
            }
        }
        switch outcome {
        case .success(let reply)?:
            return ToolOutput(text: reply.text, objects: reply.objects, count: reply.count)
        case .failure(let error)?:
            Diagnostics.toolFailed(parameters.name, error: error, since: started)
            let known = error as? ToolError ?? ToolError.storeFailure(error.localizedDescription)
            return ToolOutput(
                failure: Diagnostics.kind(of: known), text: known.message, objects: subject.objects)
        case nil:
            let seconds = Int(timeout.components.seconds)
            let error: ToolError =
                parameters.name == ToolCatalog.mediaExportName
                ? .exportTimedOut(seconds: seconds) : .timedOut(seconds: seconds)
            Diagnostics.toolFailed(parameters.name, error: error, since: started)
            return ToolOutput(
                failure: Diagnostics.kind(of: error), text: error.message, objects: subject.objects)
        }
    }

    private func concerning(_ objects: [TouchedObject]) {
        Self.subject?.set(objects)
    }

    private func contents(_ parameters: ToolCall) async throws -> ToolReply {
        guard let tool = ToolCatalog.all().first(where: { $0.name == parameters.name }) else {
            throw ToolError.unknownTool(parameters.name)
        }
        let arguments = Arguments(parameters.arguments, calendar: calendar)
        try arguments.refuseUnknown(
            tool: tool.name,
            allowed: Array((tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]).keys))

        return try await run(parameters.name, arguments)
    }

    private func run(_ name: String, _ arguments: Arguments) async throws -> ToolReply {
        if name == ToolCatalog.statusName {
            return ToolReply(
                format.status(
                    store.databaseInfo(), availability: store.availability(),
                    binaryPath: Self.binaryPath, folders: exporter?.folders ?? .shared), objects: [])
        }

        switch name {
        case ToolCatalog.dbTablesName, ToolCatalog.dbSchemaName, ToolCatalog.dbQueryName:
            return try databaseTool(name, arguments)
        case ToolCatalog.callsName, ToolCatalog.locationSharingName, ToolCatalog.labelsName,
            ToolCatalog.addressBookName, ToolCatalog.lidLookupName, ToolCatalog.channelsName:
            return try domainTool(name, arguments)
        default:
            break
        }

        let availability = store.availability()
        guard availability.isUsable else { throw ToolError.storeUnavailable(availability) }

        switch name {
        case ToolCatalog.chatsName: return try await chats(arguments)
        case ToolCatalog.chatGetName: return try await chat(arguments)
        case ToolCatalog.searchName: return try await search(arguments)
        case ToolCatalog.messageGetName: return try await message(arguments)
        case ToolCatalog.mediaName: return try await media(arguments)
        case ToolCatalog.groupGetName: return try await group(arguments)
        case ToolCatalog.mediaGetName: return try await mediaGet(arguments)
        case ToolCatalog.mediaExportName: return try await mediaExport(arguments)
        default: throw ToolError.unknownTool(name)
        }
    }


    private func chats(_ arguments: Arguments) async throws -> ToolReply {
        var query = ChatQuery()
        query.name = try arguments.optionalString("name")
        query.kinds = try arguments.chatKinds("kinds")
        query.includeArchived = try arguments.bool("include_archived")
        query.includeHidden = try arguments.bool("include_hidden")
        (query.limit, query.offset) = try arguments.page(
            defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)

        let page = try await store.chats(matching: query)
        return ToolReply(
            format.chats(page, query: query, notices: arguments.notices),
            objects: page.rows.map(names.chat), count: page.total)
    }

    private func chat(_ arguments: Arguments) async throws -> ToolReply {
        let id = try arguments.requiredIdentifier("chat_id", in: Configuration.identifierRange)
        var query = try messageQuery(arguments)
        guard let summary = try await store.chat(id: id) else {
            throw ToolError.chatNotFound(id: id)
        }
        query.chatID = id
        concerning([names.chat(summary)])

        let page = try await store.messages(matching: query)
        return ToolReply(
            format.chatPage(page, chat: summary, query: query, notices: arguments.notices),
            objects: [names.chat(summary)], count: page.total)
    }

    private func search(_ arguments: Arguments) async throws -> ToolReply {
        var query = try messageQuery(arguments)
        query.chatID = try arguments.optionalIdentifier("chat_id", in: Configuration.identifierRange)
        query.text = try arguments.optionalString("query")
        guard query.text != nil || query.starredOnly else {
            throw ToolError.badArgument(
                name: "query",
                reason: "give a phrase to find, or starred_only=true to list starred messages in every chat")
        }

        let page = try await store.messages(matching: query)
        return ToolReply(
            format.searchResults(page, query: query, notices: arguments.notices),
            objects: page.rows.map(names.message), count: page.total)
    }

    private func message(_ arguments: Arguments) async throws -> ToolReply {
        let id = try arguments.requiredIdentifier("message_id", in: Configuration.identifierRange)
        let window = try arguments.window()
        guard let message = try await store.message(id: id) else {
            throw ToolError.messageNotFound(id: id)
        }
        return ToolReply(
            format.messageDetail(
                message, characterOffset: window.characterOffset, maxCharacters: window.maxCharacters,
                notices: arguments.notices), objects: [names.message(message)])
    }

    private func media(_ arguments: Arguments) async throws -> ToolReply {
        var query = try messageQuery(arguments)
        query.chatID = try arguments.optionalIdentifier("chat_id", in: Configuration.identifierRange)
        let requestedKinds = try arguments.mediaKinds("kinds")
        query.kinds = requestedKinds.isEmpty ? MediaKind.allCases : requestedKinds

        let page = try await store.media(matching: query)
        return ToolReply(
            format.media(page, query: query, notices: arguments.notices),
            objects: page.rows.map(names.message), count: page.total)
    }

    private func group(_ arguments: Arguments) async throws -> ToolReply {
        let id = try arguments.requiredIdentifier("chat_id", in: Configuration.identifierRange)
        let page = try arguments.page(
            defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
        guard let summary = try await store.chat(id: id) else {
            throw ToolError.chatNotFound(id: id)
        }
        concerning([names.chat(summary)])
        guard summary.kind == .group else {
            throw ToolError.notAGroup(id: id, kind: summary.kind)
        }
        guard let group = try await store.group(chatID: id) else {
            throw ToolError.storeFailure(
                "chat \(id) is a group but has no ZWAGROUPINFO row — the database may be "
                    + "mid-sync; try again after opening WhatsApp")
        }
        return ToolReply(
            format.group(
                group, chat: summary, limit: page.limit, offset: page.offset,
                notices: arguments.notices), objects: [names.chat(summary)])
    }


    private func attachment(id: Int64) async throws -> (
        message: Message, attachment: Attachment, url: URL?
    ) {
        guard let message = try await store.message(id: id) else {
            throw ToolError.messageNotFound(id: id)
        }
        concerning([names.message(message)])
        guard case .attachment(let attachment) = message.body else {
            throw ToolError.noAttachment(id: id)
        }
        guard let stored = attachment.localPath else { return (message, attachment, nil) }
        guard let mediaFiles else {
            throw ToolError.mediaProblem("Attachment files are not configured in this server.")
        }
        guard let url = mediaFiles.contained(stored) else {
            guard FileManager.default.fileExists(atPath: stored) else {
                return (message, attachment, nil)
            }
            throw ToolError.mediaProblem(
                "The stored path for message \(id) is not inside WhatsApp's Message/Media folder, "
                    + "so no tool here will open it.")
        }
        return (message, attachment, url)
    }

    private var names: ObjectNames { ObjectNames(calendar: calendar) }

    private func mediaGet(_ arguments: Arguments) async throws -> ToolReply {
        let id = try arguments.requiredIdentifier("message_id", in: Configuration.identifierRange)
        let (message, attachment, url) = try await attachment(id: id)
        guard let url else {
            return ToolReply(
                format.mediaMissing(message, attachment: attachment, notices: arguments.notices),
                objects: [names.attachment(message)])
        }
        return ToolReply(
            format.mediaFacts(
                message, attachment: attachment, url: url, facts: try facts(of: url, message: id),
                notices: arguments.notices), objects: [names.attachment(message)])
    }

    private func facts(of url: URL, message id: Int64) throws -> MediaFiles.FileFacts {
        do {
            return try MediaFiles.facts(of: url)
        } catch MediaFiles.FileError.accessDenied(let path) {
            throw ToolError.accessDenied(path)
        } catch {
            throw ToolError.mediaProblem("The attachment of message \(id) is not a regular file.")
        }
    }

    private func mediaExport(_ arguments: Arguments) async throws -> ToolReply {
        let started = ContinuousClock.now
        let ids = try arguments.identifiers(
            "message_ids", in: Configuration.identifierRange, count: Configuration.exportRange)
        guard let exporter else {
            throw ToolError.mediaProblem("Exporting is not configured in this server.")
        }
        let destination = try exporter.destination()

        var sources: [(message: Message, attachment: Attachment, url: URL, facts: MediaFiles.FileFacts)] = []
        var missing: [(message: Message, attachment: Attachment)] = []
        var considered: [TouchedObject] = []
        for id in ids {
            let (message, attachment, url) = try await attachment(id: id)
            considered.append(names.attachment(message))
            concerning(considered)
            if let url {
                sources.append((message, attachment, url, try facts(of: url, message: id)))
            } else {
                missing.append((message, attachment))
            }
        }

        var exported: [ExportedMedia] = []
        var stop: ExportStop?
        for source in sources {
            if Task.isCancelled || ContinuousClock.now - started > exportBudget {
                stop = .outOfTime
                break
            }
            do {
                let copy = try exporter.export(source.url, into: destination, byteCount: source.facts.byteCount)
                exported.append(
                    ExportedMedia(
                        message: source.message, attachment: source.attachment, url: copy,
                        facts: source.facts))
            } catch let error as MediaExporter.ExportError {
                stop = .failed(id: source.message.id, error)
                break
            }
        }
        if exported.isEmpty, case .failed(let id, let error)? = stop {
            if case .destinationDenied(let refusal) = error { throw ToolError.destinationDenied(refusal: refusal) }
            throw ToolError.mediaProblem(format.exportFailure(id: id, error))
        }
        return ToolReply(
            format.mediaExport(
                exported, to: destination, missing: missing,
                notReached: sources.dropFirst(exported.count).map(\.message.id), stop: stop,
                notices: arguments.notices),
            objects: exported.map { names.attachment($0.message) })
    }


    private func domainTool(_ name: String, _ arguments: Arguments) throws -> ToolReply {
        guard let reader else { throw ToolError.explorerUnavailable }
        do {
            switch name {
            case ToolCatalog.callsName:
                var query = CallQuery()
                (query.from, query.before) = try arguments.dateRange()
                query.newestFirst = try arguments.newestFirst()
                (query.limit, query.offset) = try arguments.page(
                    defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
                let (calls, total, source) = try reader.calls(matching: query)
                return ToolReply(
                    format.calls(
                        calls, total: total, source: source, query: query, notices: arguments.notices),
                    objects: calls.map(names.call), count: total)

            case ToolCatalog.locationSharingName:
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
                let (sharing, source) = try reader.locationSharing(
                    limit: page.limit, offset: page.offset)
                return ToolReply(
                    format.locationSharing(
                        sharing, source: source, offset: page.offset, notices: arguments.notices),
                    objects: [], count: sharing.outgoingTotal + sharing.recipientTotal)

            case ToolCatalog.labelsName:
                let labelID = try arguments.optionalIdentifier(
                    "label_id", in: Configuration.labelIdentifierRange)
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
                if let id = labelID {
                    let (label, entities, total, source) = try reader.labeledEntities(
                        labelID: id, limit: page.limit, offset: page.offset)
                    guard let label else {
                        throw ToolError.badArgument(
                            name: "label_id", reason: "no label has id \(id); call whatsapp_list_labels without it")
                    }
                    return ToolReply(
                        format.labeledEntities(
                            entities, total: total, label: label, source: source,
                            offset: page.offset, notices: arguments.notices),
                        objects: [names.label(label)], count: total)
                }
                let (labels, source) = try reader.labels()
                return ToolReply(
                    format.labels(
                        labels, source: source, limit: page.limit, offset: page.offset,
                        notices: arguments.notices),
                    objects: labels.map(names.label))

            case ToolCatalog.addressBookName:
                var query = AddressBookQuery()
                query.name = try arguments.optionalString("name")
                (query.limit, query.offset) = try arguments.page(
                    defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
                let (entries, total, source) = try reader.addressBook(matching: query)
                return ToolReply(
                    format.addressBook(
                        entries, total: total, source: source, query: query, notices: arguments.notices),
                    objects: entries.map(names.person), count: total)

            case ToolCatalog.lidLookupName:
                let value = try arguments.requiredString("value")
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
                let (matches, sources, notes) = try reader.lidLookup(value)
                return ToolReply(
                    format.lidMatches(
                        matches, value: value, sources: sources, notes: notes, limit: page.limit,
                        offset: page.offset, notices: arguments.notices),
                    objects: sources.map { names.database($0.database) }, count: matches.count)

            default:
                let channelName = try arguments.optionalString("name")
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultLimit, limits: Configuration.limitRange)
                let (channels, total, source) = try reader.channels(
                    name: channelName, limit: page.limit, offset: page.offset)
                return ToolReply(
                    format.channels(
                        channels, total: total, source: source, name: channelName,
                        offset: page.offset, notices: arguments.notices),
                    objects: channels.map(names.channel), count: total)
            }
        } catch let failure as SourceError {
            throw failure.toolError
        } catch let failure as ReadOnlyDatabase.QueryFailure {
            throw ToolError.storeFailure(failure.detail)
        }
    }

    private func databaseTool(_ name: String, _ arguments: Arguments) throws -> ToolReply {
        guard let explorer else { throw ToolError.explorerUnavailable }
        let requested = try arguments.requiredString("db")
        guard let database = AllowedDatabase(rawValue: requested) else {
            throw ToolError.databaseNotAllowed(requested)
        }
        concerning([names.database(database)])
        do {
            switch name {
            case ToolCatalog.dbTablesName:
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultTableLimit, limits: Configuration.tableLimitRange)
                let (entries, source) = try explorer.tables(in: database)
                return ToolReply(
                    format.databaseTables(
                        entries, source: source, limit: page.limit, offset: page.offset,
                        notices: arguments.notices),
                    objects: [names.database(database)], count: entries.count)

            case ToolCatalog.dbSchemaName:
                let table = try arguments.optionalString("table")
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultSchemaLimit, limits: Configuration.schemaLimitRange)
                let (statements, source) = try explorer.schema(of: database, table: table)
                return ToolReply(
                    format.databaseSchema(
                        statements, table: table, source: source, limit: page.limit,
                        offset: page.offset, notices: arguments.notices),
                    objects: [names.database(database)], count: statements.count)

            default:
                let sql = try arguments.requiredString("sql")
                let page = try arguments.page(
                    defaultLimit: Configuration.defaultQueryLimit, limits: Configuration.queryLimitRange)
                let result = try explorer.select(
                    sql, in: database, limit: page.limit, offset: page.offset,
                    maxCharacters: arguments.isGiven("limit")
                        ? Configuration.longestQueryCharacters : Configuration.queryCharacters)
                return ToolReply(
                    format.queryResult(result, offset: page.offset, notices: arguments.notices),
                    objects: [names.database(database)], count: result.rows.count)
            }
        } catch let refusal as ReadOnlyDatabase.SelectRefusal {
            throw ToolError.queryRefused(refusal.detail)
        } catch let failure as SourceError {
            throw failure.toolError
        } catch let failure as ReadOnlyDatabase.QueryFailure {
            throw ToolError.storeFailure(failure.detail)
        }
    }

    private func messageQuery(_ arguments: Arguments) throws -> MessageQuery {
        var query = MessageQuery()
        (query.from, query.before) = try arguments.dateRange()
        query.fromMe = try arguments.optionalBool("from_me")
        query.starredOnly = try arguments.bool("starred_only")
        query.newestFirst = try arguments.newestFirst()
        (query.limit, query.offset) = try arguments.page(
            defaultLimit: Configuration.defaultMessageLimit, limits: Configuration.messageLimitRange)
        return query
    }

    static var binaryPath: String {
        CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            ?? "(unknown)"
    }
}

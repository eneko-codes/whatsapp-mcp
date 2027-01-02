import Foundation
import Testing

@testable import WhatsAppMCPCore

private struct MediaFixture {
    let directory: URL
    var root: URL { directory.appendingPathComponent("Message") }
    var media: URL { root.appendingPathComponent("Media") }
    var outside: URL { directory.appendingPathComponent("outside") }
    var chosen: URL { directory.appendingPathComponent("Chosen") }
    var exporter: MediaExporter { MediaExporter(folders: ChosenFolders(paths: [chosen.path], canWrite: true)) }

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whatsapp-media-\(UUID().uuidString)")
        for folder in [media, outside, chosen] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func store(_ messages: [(id: Int64, body: MessageBody, text: String?)]) -> FakeWhatsAppStore {
        let store = FakeWhatsAppStore()
        store.messagesValue = messages.map {
            Fixtures.message(id: $0.id, chatID: 1, chatName: "Robin", text: $0.text, body: $0.body)
        }
        return store
    }

    func tools(
        _ store: any WhatsAppStore, exportBudget: Duration = Configuration.exportBudget,
        timeout: Duration = Configuration.callTimeout
    ) -> WhatsAppTools {
        WhatsAppTools(
            store: store, mediaFiles: MediaFiles(root: media),
            exporter: exporter, calendar: Fixtures.calendar,
            timeout: timeout, exportBudget: exportBudget)
    }

    func file(_ name: String, _ data: Data) throws -> String {
        let url = media.appendingPathComponent(name)
        try data.write(to: url)
        return url.path
    }

    func exported() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: chosen.path).sorted()
    }
}

private final class SlowLookupStore: WhatsAppStore, @unchecked Sendable {
    let base: FakeWhatsAppStore
    let delay: Duration

    init(_ base: FakeWhatsAppStore, delay: Duration) {
        self.base = base
        self.delay = delay
    }

    func availability() -> StoreAvailability { base.availability() }
    func databaseInfo() -> DatabaseInfo { base.databaseInfo() }
    func chats(matching query: ChatQuery) async throws -> ChatPage { try await base.chats(matching: query) }
    func chat(id: Int64) async throws -> Chat? { try await base.chat(id: id) }
    func messages(matching query: MessageQuery) async throws -> MessagePage {
        try await base.messages(matching: query)
    }
    func message(id: Int64) async throws -> Message? {
        try? await Task.sleep(for: delay)
        return try await base.message(id: id)
    }
    func media(matching query: MessageQuery) async throws -> MessagePage {
        try await base.media(matching: query)
    }
    func group(chatID: Int64) async throws -> Group? { try await base.group(chatID: chatID) }
}

private func contents(
    _ tools: WhatsAppTools, _ name: String, _ arguments: [String: Value]
) async -> (text: String, isError: Bool) {
    let result = await tools.handle(.init(name: name, arguments: arguments))
    let text = result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }
        .joined(separator: "\n")
    return (text, result.isError)
}

private func ids(_ values: [Int64]) -> Value { .array(values.map { .int(Int($0)) }) }

@Suite("Attachment files")
struct MediaToolsTests {

    @Test("whatsapp_get_media reports the real path, type and size, and no hash")
    func mediaGetReportsFacts() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let bytes = Data(repeating: 7, count: 300)
        let path = try fixture.file("photo.png", bytes)
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), "an invented caption")])

        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaGetName, ["message_id": .int(10)])
        #expect(!isError, Comment(rawValue: text))
        #expect(!text.lowercased().contains("sha"))
        #expect(text.contains("type: image/png"))
        #expect(text.contains("size: 300 bytes"))
        #expect(text.contains("caption: an invented caption"))
        #expect(text.contains(URL(fileURLWithPath: path).resolvingSymlinksInPath().path))
    }

    @Test("whatsapp_get_media clips a long caption and says where it is whole")
    func mediaGetClipsCaption() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("photo.png", Data(repeating: 1, count: 8))
        let caption = "Invented caption " + String(repeating: "c", count: 2 * Configuration.textWidth)
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), caption)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaGetName, ["message_id": .int(10)])
        #expect(!isError, Comment(rawValue: text))
        #expect(
            text.hasPrefix(
                "Caption is clipped to \(Configuration.textWidth) characters in each row. Read one in full with whatsapp_get_message.\n\n"),
            Comment(rawValue: text))
        #expect(text.contains("caption: " + caption.prefix(Configuration.textWidth - 1) + "…"))
    }

    @Test("whatsapp_get_media clips a long title and says where it is whole")
    func mediaGetClipsTitle() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("doc.pdf", Data(repeating: 1, count: 8))
        let title = "Invented title " + String(repeating: "t", count: 5_000)
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path, title: title), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaGetName, ["message_id": .int(10)])
        #expect(!isError, Comment(rawValue: text))
        #expect(
            text.hasPrefix(
                "Title is clipped to \(Configuration.titleWidth) characters in each row. Read one in full with whatsapp_get_message.\n\n"),
            Comment(rawValue: String(text.prefix(200))))
        #expect(text.contains("title: " + title.prefix(Configuration.titleWidth - 1) + "…"))
        #expect(text.utf16.count <= ToolStandard.longestResult)
    }

    @Test("An evicted file is reported as not on this Mac, not as an error")
    func missingFileIsSaid() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: nil), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaGetName, ["message_id": .int(10)])
        #expect(!isError)
        #expect(text.contains("not on this Mac"))
    }

    @Test("A path outside Message/Media/ is refused by both tools, however it gets there")
    func pathsOutsideTheRootAreRefused() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let secret = fixture.outside.appendingPathComponent("secret.png")
        try Data("secret".utf8).write(to: secret)
        let link = fixture.media.appendingPathComponent("linked.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)

        for path in [
            secret.path,
            fixture.media.path + "/../../outside/secret.png",
            link.path,
            "/etc/hosts",
        ] {
            let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), nil)])
            for (tool, arguments) in [
                (ToolCatalog.mediaGetName, ["message_id": Value.int(10)]),
                (ToolCatalog.mediaExportName, ["message_ids": ids([10])]),
            ] {
                let (text, isError) = await contents(fixture.tools(store), tool, arguments)
                #expect(isError, "\(tool) opened \(path)")
                #expect(text.contains("not inside WhatsApp's Message/Media folder"))
            }
            #expect(try fixture.exported().isEmpty)
        }
    }

    @Test("A message with no attachment is refused with an explanation")
    func textMessageHasNoFile() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let store = fixture.store([(10, .text, "hello")])
        for (tool, arguments) in [
            (ToolCatalog.mediaGetName, ["message_id": Value.int(10)]),
            (ToolCatalog.mediaExportName, ["message_ids": ids([10])]),
        ] {
            let (text, isError) = await contents(fixture.tools(store), tool, arguments)
            #expect(isError)
            #expect(text.contains("has no attachment file"))
        }
    }

    @Test("A file deleted after the store reported it is absent, not an escape")
    func vanishedFileIsAbsent() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let gone = fixture.media.appendingPathComponent("gone.png").path
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: gone), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaGetName, ["message_id": .int(10)])
        #expect(!isError)
        #expect(text.contains("not on this Mac"))
    }

    @Test("Paths that only look like Message/ are refused: its sibling, itself, and its parent")
    func lookalikePathsAreRefused() throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let files = MediaFiles(root: fixture.root)
        let sibling = fixture.directory.appendingPathComponent("Message-evil")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: sibling.appendingPathComponent("a.txt"))
        let inside = try fixture.file("ok.txt", Data("x".utf8))

        #expect(files.contained(sibling.appendingPathComponent("a.txt").path) == nil)
        #expect(files.contained(fixture.root.path) == nil)
        #expect(files.contained(fixture.directory.path) == nil)
        #expect(files.contained(inside) != nil)
        #expect(files.contained(fixture.media.path + "/../Media/ok.txt") != nil)
    }

    @Test("Something that is not a regular file is refused instead of blocking on it")
    func specialFileIsRefused() throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let fifo = fixture.media.appendingPathComponent("pipe.png")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(throws: MediaFiles.FileError.self) { _ = try MediaFiles.facts(of: fifo) }
    }


    @Test("An export copies the file into the chosen folder under the name it has on disk")
    func exportCopiesDirectly() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let bytes = Data((0..<500).map { UInt8($0 % 251) })
        let path = try fixture.file("photo.heic", bytes)
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), nil)])

        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10])])
        #expect(!isError, Comment(rawValue: text))
        #expect(try fixture.exported() == ["photo.heic"])
        let copy = fixture.chosen.appendingPathComponent("photo.heic")
        #expect(try Data(contentsOf: copy) == bytes)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes)
        #expect(text.contains(copy.resolvingSymlinksInPath().path) || text.contains(copy.path))
        #expect(text.hasPrefix("1 exported to \(fixture.chosen.path)"))
    }

    @Test("An export never overwrites: a taken name gets a number before the extension")
    func exportNeverOverwrites() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("photo.heic", Data("new".utf8))
        let existing = fixture.chosen.appendingPathComponent("photo.heic")
        try Data("mine".utf8).write(to: existing)
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), nil)])
        let tools = fixture.tools(store)

        for _ in 0..<2 {
            let (text, isError) = await contents(
                tools, ToolCatalog.mediaExportName, ["message_ids": ids([10])])
            #expect(!isError, Comment(rawValue: text))
        }
        #expect(try fixture.exported() == ["photo 2.heic", "photo 3.heic", "photo.heic"])
        #expect(try Data(contentsOf: existing) == Data("mine".utf8))
        #expect(
            try Data(contentsOf: fixture.chosen.appendingPathComponent("photo 3.heic"))
                == Data("new".utf8))
    }

    @Test("Attachments that share a file name are all kept")
    func exportSharedNames() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let other = fixture.media.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let first = try fixture.file("IMG.jpg", Data("one".utf8))
        let second = other.appendingPathComponent("IMG.jpg")
        try Data("two".utf8).write(to: second)
        let store = fixture.store([
            (10, Fixtures.attachment(.photo, path: first), nil),
            (11, Fixtures.attachment(.photo, path: second.path), nil),
        ])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10, 11])])
        #expect(!isError, Comment(rawValue: text))
        #expect(try fixture.exported() == ["IMG 2.jpg", "IMG.jpg"])
        #expect(try Data(contentsOf: fixture.chosen.appendingPathComponent("IMG.jpg")) == Data("one".utf8))
        #expect(try Data(contentsOf: fixture.chosen.appendingPathComponent("IMG 2.jpg")) == Data("two".utf8))
    }

    @Test("An id given twice is exported once")
    func exportDuplicateIdentifiers() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path), nil)])
        let (_, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10, 10])])
        #expect(!isError)
        #expect(try fixture.exported() == ["a.pdf"])
    }

    @Test("Attachments that are not on this Mac are named by id and the rest is exported")
    func exportNamesMissing() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        let store = fixture.store([
            (10, Fixtures.attachment(.document, path: path), nil),
            (11, Fixtures.attachment(.photo, path: nil), nil),
        ])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10, 11])])
        #expect(!isError, Comment(rawValue: text))
        #expect(text.contains("1 not on this Mac"))
        #expect(text.contains("message 11 · "))
        #expect(try fixture.exported() == ["a.pdf"])
    }

    @Test("A wrong id refuses the whole call before any copy is made")
    func exportChecksEveryIdFirst() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path), nil), (12, .text, "hi")])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10, 12])])
        #expect(isError, Comment(rawValue: text))
        #expect(try fixture.exported().isEmpty)
    }

    @Test("An empty list, too many ids and an unknown argument are refused")
    func exportArgumentsAreChecked() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let store = fixture.store([])
        let tools = fixture.tools(store)
        let tooMany = ids((1...Int64(Configuration.exportRange.upperBound + 1)).map { $0 })
        let bound = Configuration.exportRange
        for (arguments, expected) in [
            (["message_ids": ids([])], "0 ids were given; from \(bound.lowerBound) to \(bound.upperBound) are allowed in one call"),
            (["message_ids": tooMany], "\(bound.upperBound + 1) ids were given; from \(bound.lowerBound) to \(bound.upperBound) are allowed in one call"),
            (["message_ids": Value.int(1)], "a list of ids was expected, written as an array"),
            (["message_ids": ids([0])], "each a whole number from \(Configuration.identifierRange.lowerBound)"),
            (["message_ids": Value.array([.string("10")])], "each a whole number from"),
            ([:], "Missing required argument 'message_ids'"),
            (["message_ids": ids([1]), "path": Value.string("/tmp")], "'path' is not an argument of whatsapp_export_media"),
        ] {
            let (text, isError) = await contents(tools, ToolCatalog.mediaExportName, arguments)
            #expect(isError)
            #expect(text.contains(expected), Comment(rawValue: text))
        }
        #expect(try fixture.exported().isEmpty)
    }

    @Test("An export that runs out of budget names the ids it did not reach")
    func exportBudgetStops() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let first = try fixture.file("a.pdf", Data("a".utf8))
        let second = try fixture.file("b.pdf", Data("b".utf8))
        let store = fixture.store([
            (10, Fixtures.attachment(.document, path: first), nil),
            (11, Fixtures.attachment(.document, path: second), nil),
        ])
        let (text, isError) = await contents(
            fixture.tools(store, exportBudget: .seconds(-1)), ToolCatalog.mediaExportName,
            ["message_ids": ids([10, 11])])
        #expect(!isError, Comment(rawValue: text))
        #expect(text.contains(Notice.partial(after: 0, things: "files", narrowBy: "message_ids")))
        #expect(text.contains("Not exported: 10, 11. Pass these message_ids again."))
        #expect(try fixture.exported().isEmpty)
    }

    @Test("A call abandoned at its deadline starts no further copy and says to look in the folder")
    func exportPastTheDeadlineCopiesNothingMore() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path), nil)])
        let slow = SlowLookupStore(store, delay: .seconds(2))
        let (text, isError) = await contents(
            fixture.tools(slow, timeout: .milliseconds(100)), ToolCatalog.mediaExportName,
            ["message_ids": ids([10])])
        #expect(isError)
        #expect(text.hasPrefix("The export did not finish within"), Comment(rawValue: text))
        #expect(text.contains("Look in that folder, which whatsapp_status names, before asking again"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(try fixture.exported().isEmpty)
    }

    @Test("The budget to start copies ends before the call is abandoned")
    func budgetEndsBeforeTheDeadline() {
        #expect(Configuration.exportBudget < Configuration.callTimeout)
    }

    @Test("A dangling link in the chosen folder is a taken name, not something to replace")
    func exportKeepsADanglingLink() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("photo.heic", Data("new".utf8))
        let link = fixture.chosen.appendingPathComponent("photo.heic")
        let target = fixture.directory.appendingPathComponent("nowhere")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10])])
        #expect(!isError, Comment(rawValue: text))
        #expect(try fixture.exported() == ["photo 2.heic", "photo.heic"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
    }

    @Test("A name with invisible or direction-changing characters is exported without them")
    func exportCleansTheName() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a\u{202E}b\u{200B}.png", Data("png".utf8))
        let store = fixture.store([(10, Fixtures.attachment(.photo, path: path), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10])])
        #expect(!isError, Comment(rawValue: text))
        #expect(try fixture.exported() == ["ab.png"])
    }

    @Test("Only attachments that are gone: nothing is copied and it is not an error")
    func exportOnlyMissing() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let store = fixture.store([(11, Fixtures.attachment(.photo, path: nil), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([11])])
        #expect(!isError, Comment(rawValue: text))
        #expect(text.hasPrefix("0 exported to \(fixture.chosen.path)"))
        #expect(text.contains("1 not on this Mac"))
        #expect(try fixture.exported().isEmpty)
    }

    @Test("A copy that fails after others succeeded says how many were made and which ids remain")
    func exportFailureAfterSuccesses() throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let attachment = Attachment(kind: .document, localPath: nil, fileSize: 3, duration: nil, title: nil)
        let done = ExportedMedia(
            message: Fixtures.message(id: 10, chatID: 1, chatName: "Robin", text: nil, body: .attachment(attachment)),
            attachment: attachment,
            url: fixture.chosen.appendingPathComponent("a.pdf"),
            facts: MediaFiles.FileFacts(mimeType: "application/pdf", byteCount: 3))
        let text = Format(calendar: Fixtures.calendar).mediaExport(
            [done], to: fixture.chosen, missing: [], notReached: [11, 12],
            stop: .failed(id: 11, .destinationDenied(refusal: "macOS refused access.")), notices: [])
        #expect(text.contains("Stopped after 1 files. The attachment of message 11 was not exported: macOS refused"), Comment(rawValue: text))
        #expect(text.contains("Not exported: 11, 12. Pass these message_ids again."))
        #expect(text.contains("1 exported to \(fixture.chosen.path)"))
    }

    @Test("MediaExporter numbers a name before its extension")
    func numbering() {
        #expect(MediaExporter.numbered("photo.heic", 1) == "photo.heic")
        #expect(MediaExporter.numbered("photo.heic", 2) == "photo 2.heic")
        #expect(MediaExporter.numbered("notes", 3) == "notes 3")
    }

    @Test("The largest export fits the longest result, with the widest titles")
    func largestExportFits() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let count = Configuration.exportRange.upperBound
        var messages: [(id: Int64, body: MessageBody, text: String?)] = []
        for index in 1...count {
            let path = try fixture.file(
                "file \(index) " + String(repeating: "n", count: 230) + ".bin", Data("x".utf8))
            messages.append(
                (Int64(index), Fixtures.attachment(.document, path: path, title: String(repeating: "t", count: 5_000)), nil))
        }
        let (text, isError) = await contents(
            fixture.tools(fixture.store(messages)), ToolCatalog.mediaExportName,
            ["message_ids": ids(messages.map(\.id))])
        #expect(!isError, Comment(rawValue: text))
        #expect(text.utf16.count <= ToolStandard.longestResult)
        #expect(try fixture.exported().count == count)
    }

    @Test("A copy whose size differs from the source is removed and reported")
    func incompleteCopyIsRemoved() throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let source = URL(fileURLWithPath: try fixture.file("a.pdf", Data("pdf".utf8)))
        #expect(throws: MediaExporter.ExportError.self) {
            _ = try fixture.exporter.export(source, into: fixture.chosen, byteCount: 99)
        }
        #expect(try fixture.exported().isEmpty)
    }

    @Test("With no folder chosen nothing is read or copied, and the error and the status name the tool that opens the panel")
    func exportWithoutAFolder() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path), nil)])
        let tools = WhatsAppTools(
            store: store, mediaFiles: MediaFiles(root: fixture.media),
            exporter: MediaExporter(folders: ChosenFolders(paths: [], canWrite: true)), calendar: Fixtures.calendar)
        let (text, isError) = await contents(tools, ToolCatalog.mediaExportName, ["message_ids": ids([10])])
        #expect(isError && text == ChosenFolders.noneChosen(prefix: "whatsapp"), Comment(rawValue: text))
        let (status, _) = await contents(tools, ToolCatalog.statusName, [:])
        #expect(status.contains("No folder is chosen yet") && status.contains("whatsapp_choose_folder"))
        let (chosen, _) = await contents(fixture.tools(store), ToolCatalog.statusName, [:])
        #expect(chosen.contains("the folders the person chose: \(fixture.chosen.path)."))
    }

    @Test("A destination macOS will not let this server write to is a denial")
    func unwritableDestinationIsDenied() async throws {
        let fixture = try MediaFixture()
        defer {
            chmod(fixture.chosen.path, 0o700)
            fixture.remove()
        }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        chmod(fixture.chosen.path, 0o500)
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path), nil)])
        let (text, isError) = await contents(
            fixture.tools(store), ToolCatalog.mediaExportName, ["message_ids": ids([10])])
        #expect(isError)
        #expect(text.contains("Nothing was exported. macOS refused access to '\(ToolStandard.echo(fixture.chosen.path))'"), Comment(rawValue: text))
    }

    @Test("A destination that does not exist is a failure naming the path")
    func missingDestinationFails() async throws {
        let fixture = try MediaFixture()
        defer { fixture.remove() }
        let path = try fixture.file("a.pdf", Data("pdf".utf8))
        let store = fixture.store([(10, Fixtures.attachment(.document, path: path), nil)])
        let tools = WhatsAppTools(
            store: store, mediaFiles: MediaFiles(root: fixture.root),
            exporter: MediaExporter(folders: ChosenFolders(paths: [fixture.directory.appendingPathComponent("absent").path], canWrite: true)),
            calendar: Fixtures.calendar)
        let (text, isError) = await contents(tools, ToolCatalog.mediaExportName, ["message_ids": ids([10])])
        #expect(isError)
        #expect(text.contains("was not exported to"), Comment(rawValue: text))
    }
}

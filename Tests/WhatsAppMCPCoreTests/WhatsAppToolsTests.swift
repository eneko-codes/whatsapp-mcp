import Foundation
import Testing

@testable import WhatsAppMCPCore

/// Drives the tool layer end to end against the in-memory store. No test here opens a
/// database, and nothing here could send anything: the server has no such path.
@Suite("Tool dispatch")
struct WhatsAppToolsTests {

    private func call(
        _ name: String, _ arguments: [String: Value] = [:],
        store: FakeWhatsAppStore = FakeWhatsAppStore()
    ) async -> (text: String, isError: Bool) {
        let tools = WhatsAppTools(store: store, calendar: Fixtures.calendar)
        let result = await tools.handle(.init(name: name, arguments: arguments))
        guard case .text(let text) = result.content.first else {
            return ("(no text content)", true)
        }
        return (text, result.isError)
    }

    private func stocked() -> FakeWhatsAppStore {
        let store = FakeWhatsAppStore()
        store.chatsValue = [
            Fixtures.chat(id: 1, name: "Robin", unread: 2),
            Fixtures.chat(id: 2, name: "Weekend Group", kind: .group),
            Fixtures.chat(id: 3, name: "Old thread", archived: true),
            Fixtures.chat(id: 4, name: "Quiet one", hidden: true),
        ]
        store.messagesValue = [
            Fixtures.message(id: 10, chatID: 1, chatName: "Robin", text: "bring the bread"),
            Fixtures.message(
                id: 11, chatID: 1, chatName: "Robin", text: "on my way", fromMe: true,
                at: Fixtures.date(2026, 8, 8, 9, 0), starred: true),
            Fixtures.message(
                id: 12, chatID: 2, chatName: "Weekend Group", text: nil,
                at: Fixtures.date(2026, 8, 7, 20, 0),
                body: Fixtures.attachment(.photo, path: "/tmp/invented/photo.jpg")),
        ]
        return store
    }

    // MARK: Catalogue

    @Test("Every tool has a unique name, title and description")
    func catalogueIsWellFormed() {
        let tools = ToolCatalog.all()
        let names = tools.map(\.name)
        #expect(names.count == Set(names).count)
        for tool in tools {
            #expect(tool.description?.isEmpty == false, "\(tool.name) has no description")
            #expect(tool.title?.isEmpty == false, "\(tool.name) has no title")
        }
    }

    /// The manifest's `tools` array becomes the per-tool permission switches in Claude
    /// Desktop, and is read before the server has ever run — so a tool renamed here and not
    /// there leaves a switch for a tool that no longer exists and none for the one that
    /// replaced it. Nothing at runtime would notice.
    @Test("The extension manifest lists exactly the tools this server has")
    func manifestMatchesTheCatalogue() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // WhatsAppMCPCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repository root
        let data = try Data(
            contentsOf: root.appendingPathComponent("extension/manifest.json"))
        let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let declared = (manifest?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }

        #expect(Set(declared ?? []) == Set(ToolCatalog.all().map(\.name)))
    }

    /// The installer keys on the manifest version alone, so a build whose constant and
    /// manifest disagree is one nobody can tell apart from the last.
    @Test("The server's version constant matches the manifest's")
    func versionMatchesTheManifest() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("extension/manifest.json"))
        let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(manifest?["version"] as? String == WhatsAppMCPServer.version)
    }

    /// The server is built from the system's own frameworks and nothing else. A dependency
    /// is a decision for the owner, so adding one has to break this test first.
    @Test("The package declares no third-party dependency")
    func noDependencies() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let package = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(!package.contains(".package("), "Package.swift declares a dependency")
        #expect(!package.contains(".product("))
    }

    /// Claude Desktop's schema sanitiser drops a property whose `type` is a union and
    /// hands the model a bare `{}` instead, which stays invisible until a caller happens
    /// to use that field.
    @Test("No property declares a union type")
    func noUnionTypesInSchemas() {
        for tool in ToolCatalog.all() {
            guard case .object(let schema) = tool.inputSchema,
                case .object(let properties)? = schema["properties"]
            else { continue }
            for (property, definition) in properties {
                guard case .object(let fields) = definition else { continue }
                if case .array = fields["type"] {
                    Issue.record("\(tool.name).\(property) declares a union type")
                }
            }
        }
    }

    // MARK: Availability

    @Test("A read is refused when the database is missing")
    func readsRefusedWhenMissing() async {
        let store = stocked()
        store.availabilityValue = .databaseMissing(path: "/invented/ChatStorage.sqlite")
        let (text, isError) = await call(ToolCatalog.chatsName, store: store)
        #expect(isError)
        #expect(text.hasPrefix("WhatsApp's chat database is not at:"), Comment(rawValue: text))
    }

    /// An unexpected shape must not read as "no messages". WhatsApp's storage is private
    /// and undocumented, so a schema change is the likeliest way this server goes wrong.
    @Test("An unexpected schema is reported as a fault, not as an empty result")
    func schemaChangeIsReported() async {
        let store = stocked()
        store.availabilityValue = .schemaUnexpected(missingTables: ["ZWAMESSAGE"])
        let (text, isError) = await call(ToolCatalog.chatsName, store: store)
        #expect(isError)
        #expect(text.contains("ZWAMESSAGE"))
    }

    @Test("whatsapp_status answers even when the database is unreadable")
    func statusWorksWhenUnavailable() async {
        let store = stocked()
        store.availabilityValue = .databaseMissing(path: "/invented/ChatStorage.sqlite")
        let (text, isError) = await call(ToolCatalog.statusName, store: store)
        #expect(!isError)
        #expect(text.contains("status: NOT FOUND"))
    }

    /// A table this server reads when it is there. Absent, its fields come back empty, and
    /// saying so is what keeps "this WhatsApp version has no link previews" from reading as
    /// "nobody has ever sent a link".
    @Test("whatsapp_status names an optional table this WhatsApp version does not have")
    func statusNamesReducedCapability() async {
        let store = stocked()
        store.info = DatabaseInfo(
            path: "/invented/ChatStorage.sqlite", size: 1024, modified: nil,
            absentOptionalTables: ["ZWAMESSAGEDATAITEM"], chatCount: 4, messageCount: 3)
        let (text, isError) = await call(ToolCatalog.statusName, store: store)
        #expect(!isError)
        #expect(text.contains("ZWAMESSAGEDATAITEM"))
    }

    /// `ChatStorage` was searched exhaustively for a LID→phone mapping and none exists — see
    /// the comment on `JIDDisplay`. Other databases do have pairing tables, which is what
    /// `whatsapp_lookup_lid` is for, so the status line is scoped to the chat database. That
    /// is a claim about data this server will never be able to produce, not an
    /// implementation gap, so `whatsapp_status` says so up front rather than leaving a caller
    /// to discover it by asking `whatsapp_get_group` or `whatsapp_get_message` for a phone
    /// number a `…@lid` sender simply does not carry.
    @Test("whatsapp_status states plainly that no LID-to-phone mapping exists")
    func statusStatesNoLIDToPhoneMapping() async {
        let (text, isError) = await call(ToolCatalog.statusName, store: stocked())
        #expect(!isError)
        #expect(text.contains("no LID\u{2192}phone mapping in the chat database"))
        #expect(text.contains("whatsapp_lookup_lid"))
    }

    /// Same shape of claim as the LID mapping above: `ZWACHATSESSION` and `ZWAMESSAGE` were
    /// searched for anything resembling "ephemeral", "expir…" or "disappear…" and neither
    /// carries one. Silence on this in `whatsapp_status` would read as "this server just
    /// doesn't surface it yet", which is a different and more hopeful claim than the one
    /// that is actually true.
    @Test("whatsapp_status states plainly that no disappearing-message field exists")
    func statusStatesNoDisappearingMessageField() async {
        let (text, isError) = await call(ToolCatalog.statusName, store: stocked())
        #expect(!isError)
        #expect(text.contains("no disappearing-message setting or TTL"))
    }

    // MARK: Chats

    @Test("whatsapp_list_chats hides archived chats unless asked")
    func archivedChatsAreHiddenByDefault() async {
        let (plain, _) = await call(ToolCatalog.chatsName, store: stocked())
        #expect(!plain.contains("Old thread"))

        let (included, _) = await call(
            ToolCatalog.chatsName, ["include_archived": .bool(true)], store: stocked())
        #expect(included.contains("Old thread"))
    }

    @Test("whatsapp_list_chats hides hidden chats unless asked, and flags them when it shows them")
    func hiddenChatsAreHiddenByDefault() async {
        let (plain, _) = await call(ToolCatalog.chatsName, store: stocked())
        #expect(!plain.contains("Quiet one"))

        let (included, _) = await call(
            ToolCatalog.chatsName, ["include_hidden": .bool(true)], store: stocked())
        #expect(included.contains("Quiet one"))
        #expect(included.contains("(hidden)"))
    }

    // MARK: Messages

    @Test("whatsapp_get_chat returns one conversation")
    func chatGetReturnsConversation() async {
        let (text, isError) = await call(
            ToolCatalog.chatGetName, ["chat_id": .int(1)], store: stocked())
        #expect(!isError)
        #expect(text.contains("bring the bread"))
        #expect(!text.contains("Weekend Group"))
    }

    @Test("An unknown chat id says so")
    func unknownChatIsNamed() async {
        let (text, isError) = await call(
            ToolCatalog.chatGetName, ["chat_id": .int(999)], store: stocked())
        #expect(isError)
        #expect(text.hasPrefix("No chat exists with id 999."), Comment(rawValue: text))
    }

    @Test("whatsapp_search passes its filters through unchanged")
    func searchPassesFilters() async {
        let store = stocked()
        let (_, isError) = await call(
            ToolCatalog.searchName,
            [
                "query": .string("bread"), "from_date": .string("2026-08-01"),
                "to_date": .string("2026-08-10"), "starred_only": .bool(true),
            ],
            store: store)
        #expect(!isError)
        #expect(store.lastMessageQuery?.text == "bread")
        #expect(store.lastMessageQuery?.starredOnly == true)
        #expect(store.lastMessageQuery?.from == Fixtures.date(2026, 8, 1))
        // to_date covers the whole of its day.
        #expect(store.lastMessageQuery?.before == Fixtures.date(2026, 8, 11))
    }

    /// A misspelt filter must be heard about: ignored, the search would run over every date
    /// and read as an answer about the dates asked for.
    @Test("An argument the tool does not take is refused, naming the ones it does")
    func unknownArgumentIsRefused() async {
        for stray in ["since", "until"] {
            let (text, isError) = await call(
                ToolCatalog.searchName, ["query": .string("bread"), stray: .string("2026-08-01")],
                store: stocked())
            #expect(isError)
            #expect(text.hasPrefix("'\(stray)' is not an argument of whatsapp_search."), Comment(rawValue: text))
            #expect(text.contains("from_date") && text.contains("to_date"))
        }
        let (status, statusError) = await call(
            ToolCatalog.statusName, ["verbose": .bool(true)], store: stocked())
        #expect(statusError)
        #expect(status.contains("It takes no arguments."))
    }

    @Test("whatsapp_search narrows to a chat when chat_id arrives as a number")
    func searchAppliesNumericChatID() async {
        let store = stocked()
        let (_, isError) = await call(
            ToolCatalog.searchName,
            ["query": .string("bread"), "chat_id": .int(7)],
            store: store)
        #expect(!isError)
        // The catalogue declares chat_id as a number. Decoded as a string it comes back
        // nil, the filter never reaches the store, and the search quietly widens to every
        // chat — a wrong answer wearing the shape of a right one.
        #expect(store.lastMessageQuery?.chatID == 7)
    }

    /// The line a caller sees must not depend on which tool printed it, or two tools
    /// describing the same photo disagree and neither is checkable.
    @Test("whatsapp_get_chat and whatsapp_search print the same line for the same message")
    func chatAndSearchAgreeOnALine() async throws {
        let store = stocked()
        let (chatText, _) = await call(
            ToolCatalog.chatGetName, ["chat_id": .int(1)], store: store)
        let (searchText, _) = await call(
            ToolCatalog.searchName, ["query": .string("bread"), "chat_id": .int(1)], store: store)

        // Matched on the message id, not on the word: a search header repeats the query
        // back, so "the line containing bread" would find the header instead of the row.
        let chatLine = try #require(chatText.split(separator: "\n").first(where: { $0.hasPrefix("10  ") }))
        let searchLine = try #require(searchText.split(separator: "\n").first(where: { $0.hasPrefix("10  ") }))
        // Search names the chat on each line because it spans chats; everything after that
        // is the same rendering.
        #expect(chatLine.hasSuffix("Robin: bring the bread"))
        #expect(searchLine.hasSuffix("Robin: bring the bread"))
    }

    @Test("A chat with no message in the range says so under its heading, repeating the filters")
    func emptyChatRepeatsTheFilters() async {
        let (text, isError) = await call(
            ToolCatalog.chatGetName,
            ["chat_id": .int(1), "from_date": .string("2020-01-01"), "to_date": .string("2020-01-31")],
            store: stocked())
        #expect(!isError)
        #expect(
            text.hasPrefix(
                "Robin · id=1 · 0 matching · from 2020-01-01T00:00 · before 2020-02-01T00:00 · newest first\n\n"
                    + "No messages matched from 2020-01-01T00:00 · before 2020-02-01T00:00."),
            Comment(rawValue: text))
    }

    @Test("A range that ends before it starts is refused")
    func invertedRangeIsRefused() async {
        let (_, isError) = await call(
            ToolCatalog.searchName,
            ["query": .string("bread"), "from_date": .string("2026-08-10"), "to_date": .string("2026-08-01")],
            store: stocked())
        #expect(isError)
    }

    /// A message with no text is a photo or a sticker, not an empty message. Saying which
    /// is the difference between a record and a gap.
    @Test("A message with no text still says what it was")
    func mediaMessagesSayTheirKind() async {
        let (text, isError) = await call(
            ToolCatalog.chatGetName, ["chat_id": .int(2)], store: stocked())
        #expect(!isError)
        #expect(text.contains("[photo]"))
    }

    @Test("A voice note says it is a voice note, with its length")
    func voiceNoteSaysSoWithLength() async {
        let store = stocked()
        store.messagesValue.append(
            Fixtures.message(
                id: 20, chatID: 1, chatName: "Robin", text: nil,
                at: Fixtures.date(2026, 8, 9, 11, 0),
                body: Fixtures.attachment(.voiceNote, duration: 14)))

        let (text, isError) = await call(
            ToolCatalog.chatGetName, ["chat_id": .int(1)], store: store)
        #expect(!isError)
        #expect(text.contains("[voice note 0:14]"))
    }

    @Test("A deleted message says the text is gone rather than showing an empty line")
    func deletedMessageSaysSo() async {
        let store = stocked()
        store.messagesValue.append(
            Fixtures.message(
                id: 21, chatID: 1, chatName: "Robin", text: nil,
                at: Fixtures.date(2026, 8, 9, 11, 30), body: .deletedForEveryone))

        let (text, isError) = await call(
            ToolCatalog.chatGetName, ["chat_id": .int(1)], store: store)
        #expect(!isError)
        #expect(text.contains("[deleted for everyone]"))
    }

    /// A group event has no sender or body in the ordinary sense, so it must never fall
    /// into the "who: text" layout with the actor's JID standing in for both.
    @Test("A group event renders its actor, subject and code, not a bare JID")
    func groupEventRendersActorAndSubject() async {
        let store = stocked()
        store.messagesValue.append(
            Fixtures.message(
                id: 13, chatID: 2, chatName: "Weekend Group", text: nil,
                at: Fixtures.date(2026, 8, 8, 10, 0),
                body: .groupEvent(
                    GroupEvent(
                        code: 2,
                        actor: Identity(jid: "1@lid", displayName: "Grace Hopper"),
                        subject: Identity(
                            jid: "12125550102@s.whatsapp.net", displayName: "+12125550102")))))

        let (text, isError) = await call(ToolCatalog.chatGetName, ["chat_id": .int(2)], store: store)

        #expect(!isError)
        #expect(text.contains("[group event 2] Grace Hopper → +12125550102"))
    }

    @Test("A group event with no resolvable subject still names its actor")
    func groupEventWithNoSubjectStillNamesActor() async {
        let store = stocked()
        store.messagesValue.append(
            Fixtures.message(
                id: 14, chatID: 2, chatName: "Weekend Group", text: nil,
                at: Fixtures.date(2026, 8, 8, 10, 1),
                body: .groupEvent(
                    GroupEvent(
                        code: nil,
                        actor: Identity(
                            jid: "12125550103@s.whatsapp.net", displayName: "+12125550103"),
                        subject: nil))))

        let (text, isError) = await call(ToolCatalog.chatGetName, ["chat_id": .int(2)], store: store)

        #expect(!isError)
        #expect(text.contains("[group event] +12125550103"))
        #expect(!text.contains("→"))
    }

    // MARK: whatsapp_get_message

    @Test("whatsapp_get_message opens one message up, mentions and vCard included")
    func messageGetShowsEverything() async {
        let store = stocked()
        store.messagesValue.append(
            Message(
                id: 30, chatID: 1, chatName: "Robin", date: Fixtures.date(2026, 8, 9, 13, 0),
                sentDate: Fixtures.date(2026, 8, 9, 13, 0), isFromMe: false,
                sender: Identity(jid: "1@lid", displayName: "Robin"),
                delivery: DeliveryState(rawCode: 13, errorCode: nil),
                body: .contactCard(
                    ContactCard(
                        name: "Invented Contact", vcard: "BEGIN:VCARD\nEND:VCARD",
                        typeCode: MessageTypeCode.contact)!),
                text: "here you go @Sam (10000000000001)",
                mentions: [Mention(digits: "10000000000001", name: "Sam")]))

        let (text, isError) = await call(
            ToolCatalog.messageGetName, ["message_id": .int(30)], store: store)

        #expect(!isError)
        #expect(text.contains("BEGIN:VCARD"))
        #expect(text.contains("10000000000001@lid"))
        // The delivery code goes up as a number, with the reason it is not given a word.
        #expect(text.contains("delivery code: 13"))
        #expect(text.contains("will not guess"))
    }

    @Test("whatsapp_get_message lays out an attachment's fields, a link preview, a location and a group event")
    func messageGetShowsEachBody() async {
        let store = stocked()
        let actor = Identity(jid: "5@lid", displayName: "Invented Actor")
        let subject = Identity(jid: "12125550105@s.whatsapp.net", displayName: "+12125550105")
        store.messagesValue += [
            Fixtures.message(
                id: 40, chatID: 1, chatName: "Robin", text: "the report",
                body: .attachment(
                    Attachment(
                        kind: .document, localPath: "/invented/Message/Media/report.pdf",
                        fileSize: 2048, duration: nil, title: "report.pdf",
                        author: "Invented Author", remoteURL: "https://example.com/invented"))),
            Fixtures.message(
                id: 41, chatID: 1, chatName: "Robin", text: "see https://example.com",
                body: .link(LinkPreview(url: "https://example.com", title: "Example title", summary: "Example summary"))),
            Fixtures.message(
                id: 42, chatID: 1, chatName: "Robin", text: nil,
                body: .location(Coordinates(latitude: 12.5, longitude: -45.25))),
            Fixtures.message(
                id: 43, chatID: 2, chatName: "Weekend Group", text: nil,
                body: .groupEvent(GroupEvent(code: 4, actor: actor, subject: subject))),
        ]
        func detail(_ id: Int64) async -> [String] {
            let (text, _) = await call(ToolCatalog.messageGetName, ["message_id": .int(Int(id))], store: store)
            return text.split(separator: "\n").map(String.init)
        }
        let document = await detail(40)
        for line in [
            "body: document", "filename: report.pdf", "author: Invented Author", "size: 2 KB",
            "file: /invented/Message/Media/report.pdf",
            "whatsapp url: https://example.com/invented — this server never fetches it",
        ] {
            #expect(document.contains(line), Comment(rawValue: line))
        }
        let link = await detail(41)
        for line in ["body: link", "url: https://example.com", "preview title: Example title", "preview summary: Example summary"] {
            #expect(link.contains(line), Comment(rawValue: line))
        }
        let place = await detail(42)
        #expect(place.contains("body: location") && place.contains("coordinates: 12.500000, -45.250000"))
        let event = await detail(43)
        for line in [
            "body: group event", "event code: 4 — not decoded to a verb", "actor: Invented Actor  5@lid",
            "subject: +12125550105  12125550105@s.whatsapp.net",
        ] {
            #expect(event.contains(line), Comment(rawValue: line))
        }
    }

    @Test("An unknown message id says so")
    func unknownMessageIsNamed() async {
        let (text, isError) = await call(
            ToolCatalog.messageGetName, ["message_id": .int(999)], store: stocked())
        #expect(isError)
        #expect(text.hasPrefix("No message exists with id 999."), Comment(rawValue: text))
    }

    // MARK: whatsapp_list_media

    @Test("whatsapp_list_media narrows to a chat and to the kinds asked for")
    func mediaAppliesChatIDAndKinds() async {
        let store = stocked()
        let (_, isError) = await call(
            ToolCatalog.mediaName,
            ["chat_id": .int(7), "kinds": .array([.string("photo")])],
            store: store)
        #expect(!isError)
        #expect(store.lastMessageQuery?.chatID == 7)
        // Reading an argument name the catalogue does not declare cannot fail loudly; it
        // just yields nothing, so the filter silently never applies.
        #expect(store.lastMessageQuery?.kinds == [.photo])
    }

    /// WhatsApp attaches a `ZWAMEDIAITEM` row to a plain text message for its link-preview
    /// thumbnail, so "has a media row" is not the same question as "is an attachment". An
    /// absent "kinds" argument has to mean every kind this tool covers, not "no filter".
    @Test("whatsapp_list_media defaults to every media kind when none are named")
    func mediaDefaultsToEveryKind() async {
        let store = stocked()
        let (_, isError) = await call(ToolCatalog.mediaName, [:], store: store)
        #expect(!isError)
        #expect(store.lastMessageQuery?.kinds == MediaKind.allCases)
    }

    @Test("An unknown media kind is refused rather than quietly dropped")
    func unknownMediaKindIsRefused() async {
        let (text, isError) = await call(
            ToolCatalog.mediaName, ["kinds": .array([.string("hologram")])], store: stocked())
        #expect(isError)
        #expect(text.contains("hologram"))
    }

    @Test("A downloaded attachment's path reaches the caller")
    func mediaPathIsRendered() async {
        let (text, isError) = await call(ToolCatalog.mediaName, [:], store: stocked())
        #expect(!isError)
        // Without this the tool lists attachments it will not tell you how to open, which
        // is most of the reason to call it at all.
        #expect(text.contains("/tmp/invented/photo.jpg"))
    }

    @Test("An attachment that is not on this Mac is explained rather than left blank")
    func absentMediaPathIsStated() async {
        let store = stocked()
        store.messagesValue = [
            Fixtures.message(
                id: 40, chatID: 1, chatName: "Robin", text: nil,
                body: Fixtures.attachment(.sticker))
        ]
        let (text, isError) = await call(ToolCatalog.mediaName, [:], store: store)

        #expect(!isError)
        #expect(text.contains("not on this Mac"))
    }

    // MARK: whatsapp_get_group

    @Test("whatsapp_get_group lists members and metadata for a group chat")
    func groupGetListsRosterAndMetadata() async {
        let store = stocked()
        store.groupValue[2] = Group(
            creationDate: Fixtures.date(2026, 1, 1),
            creator: Identity(jid: "9@lid", displayName: "Invented Founder"),
            subjectChangedDate: Fixtures.date(2026, 2, 3, 10, 30),
            subjectChangedBy: Identity(jid: "8@lid", displayName: "Invented Renamer"),
            pictureID: "pic-invented",
            members: [
                GroupMember(
                    identity: Identity(jid: "1@lid", displayName: "Robin"), isAdmin: true,
                    isActive: true),
                GroupMember(
                    identity: Identity(jid: "2@lid", displayName: "2@lid"), isAdmin: false,
                    isActive: nil),
            ])

        let (text, isError) = await call(
            ToolCatalog.groupGetName, ["chat_id": .int(2)], store: store)
        #expect(!isError, Comment(rawValue: text))
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "Weekend Group · id=2 · 2 members")
        #expect(lines.contains("Created by Invented Founder on 2026-01-01T00:00"))
        #expect(lines.contains("Name last changed 2026-02-03T10:30 by Invented Renamer"))
        #expect(lines.contains("Picture id: pic-invented — the file itself is not on this Mac"))
        #expect(lines.contains("1@lid  Robin  (admin)"))
        #expect(lines.contains("2@lid  2@lid"))
    }

    @Test("whatsapp_get_group refuses a chat that is not a group")
    func groupGetRefusesNonGroupChat() async {
        let (text, isError) = await call(
            ToolCatalog.groupGetName, ["chat_id": .int(1)], store: stocked())
        #expect(isError)
        #expect(text.hasPrefix("Chat 1 is not a group: its kind is individual."), Comment(rawValue: text))
    }

    @Test("whatsapp_get_group on an unknown chat id says so")
    func groupGetUnknownChatIsNamed() async {
        let (text, isError) = await call(
            ToolCatalog.groupGetName, ["chat_id": .int(999)], store: stocked())
        #expect(isError)
        #expect(text.hasPrefix("No chat exists with id 999."), Comment(rawValue: text))
    }

    // MARK: Safety

    @Test("An unknown tool name is refused")
    func unknownToolIsRefused() async {
        let (_, isError) = await call("whatsapp_delete_everything", store: stocked())
        #expect(isError)
    }

    /// The whole catalogue, not a hard-coded list: a tool added later that could send,
    /// edit or delete would have to declare itself here, and this fails when it does.
    /// This server reads WhatsApp, never changes it and keeps nothing, so there is no
    /// exception.
    @Test("Every tool in the catalogue is read-only")
    func everyToolIsReadOnly() {
        for tool in ToolCatalog.all() {
            #expect(tool.annotations.readOnlyHint == true, "\(tool.name) is not read-only")
            #expect(tool.annotations.destructiveHint != true, "\(tool.name) claims to destroy")
            #expect(tool.annotations.openWorldHint != true, "\(tool.name) claims to leave this Mac")
        }
    }

    /// WhatsApp documents none of these codes; they were read off a real store, and a
    /// change to the mapping would relabel every chat without any other test noticing.
    @Test("Each chat kind maps to its stored session type and back")
    func chatKindCodes() {
        for (kind, code) in [(ChatKind.individual, 0), (.group, 1), (.broadcast, 2), (.status, 3)] {
            #expect(kind.sessionTypeCode == code)
            #expect(ChatKind(sessionTypeCode: code) == kind)
        }
        #expect(ChatKind(sessionTypeCode: 42) == .unknown)
        #expect(ChatKind.unknown.sessionTypeCode == -1)
    }

    @Test("A store failure is reported rather than swallowed")
    func storeFailureIsReported() async {
        let store = stocked()
        store.failure = ToolError.storeFailure("database is locked")
        let (text, isError) = await call(ToolCatalog.chatsName, store: store)
        #expect(isError)
        #expect(text == "WhatsApp's database returned an error: database is locked")
    }
}

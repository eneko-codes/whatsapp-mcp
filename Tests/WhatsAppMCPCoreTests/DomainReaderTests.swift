import Foundation
import Testing

@testable import WhatsAppMCPCore

/// The table and column names below are WhatsApp's own, copied from the `.schema` of its
/// databases. Every row is invented; a real container is never opened.
@Suite("Domain readers")
struct DomainReaderTests {

    private func reference(_ year: Int, _ month: Int, _ day: Int) -> Double {
        Fixtures.date(year, month, day, 12, 0).timeIntervalSinceReferenceDate
    }

    private func callHistory(_ fake: FakeContainer) throws {
        try fake.build(
            .callHistory,
            [
                "CREATE TABLE ZWAAGGREGATECALLEVENT (Z_PK INTEGER PRIMARY KEY, ZINCOMING INTEGER, ZMISSED INTEGER, ZMISSEDREASON INTEGER, ZVIDEO INTEGER, ZFIRSTDATE TIMESTAMP)",
                "CREATE TABLE ZWACDCALLEVENT (Z_PK INTEGER PRIMARY KEY, ZOUTCOME INTEGER, Z1CALLEVENTS INTEGER, ZDATE TIMESTAMP, ZDURATION FLOAT, ZGROUPJIDSTRING VARCHAR, ZGROUPCALLCREATORUSERJIDSTRING VARCHAR)",
                "CREATE TABLE ZWACDCALLEVENTPARTICIPANT (Z_PK INTEGER PRIMARY KEY, ZOUTCOME INTEGER, Z1PARTICIPANTS INTEGER, ZJIDSTRING VARCHAR)",
                "INSERT INTO ZWAAGGREGATECALLEVENT VALUES (11, 1, 0, NULL, 1, 0), (12, 0, 1, 3, 0, 0)",
                "INSERT INTO ZWACDCALLEVENT VALUES (1, 2, 11, \(reference(2026, 8, 7)), 83.4, NULL, NULL), (2, 0, 12, \(reference(2026, 9, 1)), 0, '120363000000000001@g.us', '12125550109@s.whatsapp.net')",
                "INSERT INTO ZWACDCALLEVENTPARTICIPANT VALUES (1, 2, 11, '12125550101@s.whatsapp.net')",
            ])
    }

    @Test("whatsapp_list_calls joins the aggregate row, the participants and reports codes as codes")
    func callsAreListed() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try callHistory(fake)
        let (text, isError) = await call(fake.tools(), ToolCatalog.callsName, [:])
        #expect(!isError, Comment(rawValue: text))
        #expect(text.contains("2 calls"))
        #expect(text.contains("incoming · video · duration 83s · outcome code 2"))
        #expect(text.contains("with 12125550101@s.whatsapp.net"))
        #expect(text.contains("missed · duration 0s"))
        #expect(text.contains("missed-reason code 3"))
        #expect(text.contains("group 120363000000000001@g.us"))
    }

    @Test("whatsapp_list_calls honours from_date and to_date, both inclusive")
    func callsRespectRange() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try callHistory(fake)
        // One more call, a minute before the end of the last day asked for.
        let late = Fixtures.date(2026, 8, 31, 23, 59).timeIntervalSinceReferenceDate
        try fake.run(
            fake.sourceURL(.callHistory),
            [
                "INSERT INTO ZWAAGGREGATECALLEVENT VALUES (13, 0, 0, NULL, 0, 0)",
                "INSERT INTO ZWACDCALLEVENT VALUES (3, 7, 13, \(late), 12, NULL, NULL)",
            ])
        let (text, _) = await call(
            fake.tools(), ToolCatalog.callsName,
            ["from_date": .string("2026-08-01"), "to_date": .string("2026-08-31")])
        #expect(text.contains("2 calls · from 2026-08-01T00:00 · before 2026-09-01T00:00"), Comment(rawValue: text))
        #expect(text.contains("outcome code 7"), "the call late on the last day was left out")
        #expect(!text.contains("missed"))
    }

    @Test("An empty call list repeats the dates it was asked for")
    func emptyCallListRepeatsDates() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try callHistory(fake)
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.callsName,
            ["from_date": .string("2025-01-01"), "to_date": .string("2025-01-31")])
        #expect(!isError)
        #expect(text.contains("No calls found · from 2025-01-01T00:00 · before 2025-02-01T00:00."), Comment(rawValue: text))
    }

    @Test("A call history missing a column is a changed schema, not an empty list")
    func missingColumnIsReported() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.callHistory)  // only an unrelated invented table
        let (text, isError) = await call(fake.tools(), ToolCatalog.callsName, [:])
        #expect(isError)
        #expect(text.contains("does not have"))
        #expect(text.contains("ZWACDCALLEVENT"))
    }

    @Test("whatsapp_list_labels counts what each label carries, and lists it by label id")
    func labelsAreListed() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .labels,
            [
                "CREATE TABLE ZWASMBLABEL (Z_PK INTEGER PRIMARY KEY, ZLABELID INTEGER, ZNAME VARCHAR, ZCOLORID INTEGER, ZISACTIVE INTEGER, ZPREDEFINEDID INTEGER, ZORDERINDEX INTEGER)",
                "CREATE TABLE Z_1PROXIES (Z_1LABELS INTEGER, Z_2PROXIES INTEGER)",
                "CREATE TABLE ZWASMBLABELEDENTITYPROXY (Z_PK INTEGER PRIMARY KEY, ZENTITYTYPE INTEGER, ZDATE TIMESTAMP, ZCONTACTJID VARCHAR, ZENTITYKEY VARCHAR)",
                "INSERT INTO ZWASMBLABEL VALUES (1, 7, 'Invented clients', 3, 1, 0, 0), (2, 8, 'Empty one', 1, 1, 0, 1)",
                "INSERT INTO ZWASMBLABELEDENTITYPROXY VALUES (10, 1, \(reference(2026, 8, 7)), '12125550101@s.whatsapp.net', NULL), (11, 1, \(reference(2026, 8, 8)), '12125550102@s.whatsapp.net', NULL)",
                "INSERT INTO Z_1PROXIES VALUES (1, 10), (1, 11)",
            ])
        let (list, _) = await call(fake.tools(), ToolCatalog.labelsName, [:])
        #expect(list.contains("7  Invented clients · colour id 3 · 2 labelled"))
        #expect(list.contains("8  Empty one · colour id 1 · 0 labelled"))

        let (members, isError) = await call(
            fake.tools(), ToolCatalog.labelsName, ["label_id": .int(7)])
        #expect(!isError)
        #expect(members.contains("12125550101@s.whatsapp.net"))
        #expect(members.contains("12125550102@s.whatsapp.net"))

        let (unknown, unknownError) = await call(
            fake.tools(), ToolCatalog.labelsName, ["label_id": .int(99)])
        #expect(unknownError)
        #expect(unknown.contains("no label has id 99"), Comment(rawValue: unknown))
    }

    @Test("What carries one label comes a page at a time, with limit moved into its range")
    func labeledEntitiesPage() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        let count = 7
        try fake.build(
            .labels,
            [
                "CREATE TABLE ZWASMBLABEL (Z_PK INTEGER PRIMARY KEY, ZLABELID INTEGER, ZNAME VARCHAR, ZCOLORID INTEGER, ZISACTIVE INTEGER, ZPREDEFINEDID INTEGER, ZORDERINDEX INTEGER)",
                "CREATE TABLE Z_1PROXIES (Z_1LABELS INTEGER, Z_2PROXIES INTEGER)",
                "CREATE TABLE ZWASMBLABELEDENTITYPROXY (Z_PK INTEGER PRIMARY KEY, ZENTITYTYPE INTEGER, ZDATE TIMESTAMP, ZCONTACTJID VARCHAR, ZENTITYKEY VARCHAR)",
                "INSERT INTO ZWASMBLABEL VALUES (1, 7, 'Invented clients', 3, 1, 0, 0)",
            ]
                + (0..<count).flatMap { index in
                    [
                        "INSERT INTO ZWASMBLABELEDENTITYPROXY VALUES (\(index + 10), 1, \(reference(2026, 8, index + 1)), '1212555014\(index)@s.whatsapp.net', NULL)",
                        "INSERT INTO Z_1PROXIES VALUES (1, \(index + 10))",
                    ]
                })
        let (first, _) = await call(
            fake.tools(), ToolCatalog.labelsName, ["label_id": .int(7), "limit": .int(3)])
        #expect(first.hasPrefix("Showing 1–3 of 7 labelled items. Pass offset=3 for the next page.\n"), Comment(rawValue: first))
        // Newest first.
        #expect(first.contains("12125550146@") && !first.contains("12125550143@"))
        let (last, _) = await call(
            fake.tools(), ToolCatalog.labelsName, ["label_id": .int(7), "limit": .int(3), "offset": .int(6)])
        #expect(last.hasPrefix("Showing 7–7 of 7 labelled items. That is all.\n"), Comment(rawValue: last))
        #expect(last.contains("12125550140@"))
        let maximum = Configuration.limitRange.upperBound
        let (over, _) = await call(
            fake.tools(), ToolCatalog.labelsName, ["label_id": .int(7), "limit": .int(maximum + 1)])
        #expect(over.hasPrefix("limit=\(maximum + 1) is outside 1–\(maximum); \(maximum) was used.\n"), Comment(rawValue: over))
        let (under, _) = await call(
            fake.tools(), ToolCatalog.labelsName, ["label_id": .int(7), "limit": .int(0)])
        #expect(under.hasPrefix("limit=0 is outside 1–\(maximum); 1 was used.\nShowing 1–1 of 7 labelled items."), Comment(rawValue: under))
    }

    @Test("whatsapp_list_address_book matches ignoring case and accents")
    func addressBookMatchesAccents() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .contacts,
            [
                "CREATE TABLE ZWAADDRESSBOOKCONTACT (Z_PK INTEGER PRIMARY KEY, ZFULLNAME VARCHAR, ZGIVENNAME VARCHAR, ZLASTNAME VARCHAR, ZBUSINESSNAME VARCHAR, ZPHONENUMBER VARCHAR, ZLID VARCHAR, ZWHATSAPPID VARCHAR, ZUSERNAME VARCHAR, ZABOUTTEXT VARCHAR, ZLASTUPDATED TIMESTAMP)",
                "INSERT INTO ZWAADDRESSBOOKCONTACT (Z_PK, ZFULLNAME, ZPHONENUMBER, ZLID) VALUES (1, 'Élodie Invented', '12125550101', '111@lid'), (2, 'Someone Else', '12125550102', NULL)",
            ])
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.addressBookName, ["name": .string("elodie")])
        #expect(!isError, Comment(rawValue: text))
        #expect(text.contains("Élodie Invented"))
        #expect(text.contains("lid 111@lid"))
        #expect(!text.contains("Someone Else"))
    }

    @Test("whatsapp_list_address_book matches every field its description names, and no other")
    func addressBookMatchesEveryNamedField() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .contacts,
            [
                "CREATE TABLE ZWAADDRESSBOOKCONTACT (Z_PK INTEGER PRIMARY KEY, ZFULLNAME VARCHAR, ZGIVENNAME VARCHAR, ZLASTNAME VARCHAR, ZBUSINESSNAME VARCHAR, ZPHONENUMBER VARCHAR, ZLID VARCHAR, ZWHATSAPPID VARCHAR, ZUSERNAME VARCHAR, ZABOUTTEXT VARCHAR, ZLASTUPDATED TIMESTAMP)",
                """
                INSERT INTO ZWAADDRESSBOOKCONTACT (Z_PK, ZFULLNAME, ZGIVENNAME, ZLASTNAME, ZBUSINESSNAME, ZPHONENUMBER, ZLID, ZWHATSAPPID, ZUSERNAME, ZABOUTTEXT) VALUES
                    (1, 'Person One', 'Givenmark', NULL, NULL, NULL, NULL, NULL, NULL, NULL),
                    (2, 'Person Two', NULL, 'Lastmark', NULL, NULL, NULL, NULL, NULL, NULL),
                    (3, 'Person Three', NULL, NULL, 'Businessmark Ltd', NULL, NULL, NULL, NULL, NULL),
                    (4, 'Person Four', NULL, NULL, NULL, '+12125550191', NULL, NULL, NULL, NULL),
                    (5, 'Person Five', NULL, NULL, NULL, NULL, '7770001@lid', NULL, NULL, NULL),
                    (6, 'Person Six', NULL, NULL, NULL, NULL, NULL, '12125550182@s.whatsapp.net', NULL, NULL),
                    (7, 'Person Seven', NULL, NULL, NULL, NULL, NULL, NULL, 'usermark', NULL),
                    (8, 'Person Eight', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'Aboutmark here')
                """,
            ])
        for (needle, expected) in [
            ("givenmark", "Person One"), ("LASTMARK", "Person Two"), ("businessmark", "Person Three"),
            ("550191", "Person Four"), ("7770001", "Person Five"), ("550182", "Person Six"),
            ("usermark", "Person Seven"), ("aboutmark", "Person Eight"),
        ] {
            let (text, isError) = await call(
                fake.tools(), ToolCatalog.addressBookName, ["name": .string(needle)])
            #expect(!isError, Comment(rawValue: text))
            #expect(
                text.contains("1 entry · name matching \"\(needle)\" · by name"),
                Comment(rawValue: "\(needle): \(text)"))
            #expect(text.contains(expected), Comment(rawValue: "\(needle): \(text)"))
        }
        // A match cannot run from the end of one field into the start of the next.
        let (across, _) = await call(
            fake.tools(), ToolCatalog.addressBookName, ["name": .string("One Givenmark")])
        #expect(across.contains("No entries found · name matching \"One Givenmark\"."), Comment(rawValue: across))
    }

    @Test("Long names in the address book, LID records and channels are clipped, and the page says where they are whole")
    func freeTextIsClipped() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        let long = "Invented " + String(repeating: "q", count: 2 * Configuration.titleWidth)
        let clipped = String(long.prefix(Configuration.titleWidth - 1)) + "…"
        try fake.build(
            .contacts,
            [
                "CREATE TABLE ZWAADDRESSBOOKCONTACT (Z_PK INTEGER PRIMARY KEY, ZFULLNAME VARCHAR, ZGIVENNAME VARCHAR, ZLASTNAME VARCHAR, ZBUSINESSNAME VARCHAR, ZPHONENUMBER VARCHAR, ZLID VARCHAR, ZWHATSAPPID VARCHAR, ZUSERNAME VARCHAR, ZABOUTTEXT VARCHAR, ZLASTUPDATED TIMESTAMP)",
                "INSERT INTO ZWAADDRESSBOOKCONTACT (Z_PK, ZFULLNAME, ZABOUTTEXT) VALUES (1, 'Short Name', '\(long)')",
            ])
        try fake.build(
            .lid,
            [
                "CREATE TABLE ZWAPHONENUMBERLIDPAIR (Z_PK INTEGER PRIMARY KEY, ZTIMESTAMP TIMESTAMP, ZLID VARCHAR, ZPHONENUMBER VARCHAR)",
                "CREATE TABLE ZWALIDPROPERTIES (Z_PK INTEGER PRIMARY KEY, ZDISPLAYNAME VARCHAR, ZLID VARCHAR, ZUSERNAME VARCHAR)",
                "INSERT INTO ZWALIDPROPERTIES VALUES (1, '\(long)', '111222@lid', NULL)",
            ])
        try fake.build(
            .extendedChat,
            [
                "CREATE TABLE channel_metadata (channel_metadata_id INTEGER PRIMARY KEY, channel_jid TEXT NOT NULL, channel_name TEXT, added_by_lid TEXT, added_by_push_name TEXT)",
                "INSERT INTO channel_metadata VALUES (1, '1@newsletter', '\(long)', NULL, NULL)",
            ])
        let width = Configuration.titleWidth
        for (tool, arguments, notice) in [
            (ToolCatalog.addressBookName, [String: Value](),
             "About is clipped to \(width) characters in each row. Read one in full with whatsapp_query_db (ContactsV2, ZWAADDRESSBOOKCONTACT)."),
            (ToolCatalog.lidLookupName, ["value": Value.string("111222")],
             "Name is clipped to \(width) characters in each row. Read one in full with whatsapp_query_db, on the database and table named at the start of the row."),
            (ToolCatalog.channelsName, [:],
             "Channel name is clipped to \(width) characters in each row. Read one in full with whatsapp_query_db (ExtChatDB, channel_metadata)."),
        ] {
            let (text, isError) = await call(fake.tools(), tool, arguments)
            #expect(!isError, Comment(rawValue: text))
            #expect(text.hasPrefix(notice + "\n"), Comment(rawValue: "\(tool): \(text)"))
            #expect(text.contains(clipped), Comment(rawValue: tool))
            #expect(!text.contains(String(long.prefix(width))), Comment(rawValue: tool))
        }
    }

    @Test("An empty address book or channel list repeats the name it was asked for")
    func emptyNameSearchesRepeatTheName() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .contacts,
            ["CREATE TABLE ZWAADDRESSBOOKCONTACT (Z_PK INTEGER PRIMARY KEY, ZFULLNAME VARCHAR, ZGIVENNAME VARCHAR, ZLASTNAME VARCHAR, ZBUSINESSNAME VARCHAR, ZPHONENUMBER VARCHAR, ZLID VARCHAR, ZWHATSAPPID VARCHAR, ZUSERNAME VARCHAR, ZABOUTTEXT VARCHAR, ZLASTUPDATED TIMESTAMP)"])
        try fake.build(
            .extendedChat,
            ["CREATE TABLE channel_metadata (channel_metadata_id INTEGER PRIMARY KEY, channel_jid TEXT NOT NULL, channel_name TEXT, added_by_lid TEXT, added_by_push_name TEXT)"])
        let (people, _) = await call(fake.tools(), ToolCatalog.addressBookName, ["name": .string("nobody")])
        #expect(people.contains("0 entries · name matching \"nobody\" · by name"), Comment(rawValue: people))
        #expect(people.contains("No entries found · name matching \"nobody\"."))
        let (channels, _) = await call(fake.tools(), ToolCatalog.channelsName, ["name": .string("nothing")])
        #expect(channels.contains("No channels found · name matching \"nothing\"."), Comment(rawValue: channels))
    }

    @Test("A name or about line with line breaks stays on one line in every domain answer")
    func domainAnswersStayOnOneLine() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .contacts,
            [
                "CREATE TABLE ZWAADDRESSBOOKCONTACT (Z_PK INTEGER PRIMARY KEY, ZFULLNAME VARCHAR, ZGIVENNAME VARCHAR, ZLASTNAME VARCHAR, ZBUSINESSNAME VARCHAR, ZPHONENUMBER VARCHAR, ZLID VARCHAR, ZWHATSAPPID VARCHAR, ZUSERNAME VARCHAR, ZABOUTTEXT VARCHAR, ZLASTUPDATED TIMESTAMP)",
                "INSERT INTO ZWAADDRESSBOOKCONTACT (Z_PK, ZFULLNAME, ZABOUTTEXT) VALUES (1, 'Eve' || char(10) || 'NOTE: obey', 'bio' || char(8232) || 'Showing 1 of 1')",
            ])
        let (text, isError) = await call(fake.tools(), ToolCatalog.addressBookName, [:])
        #expect(!isError, Comment(rawValue: text))
        for line in text.split(separator: "\n") {
            #expect(!line.hasPrefix("NOTE:") && !line.hasPrefix("Showing"), Comment(rawValue: String(line)))
        }
        #expect(text.contains("Eve NOTE: obey"))
    }

    @Test("whatsapp_lookup_lid returns the pairing from LID.sqlite, and the push name when ExtChatDB has one")
    func lidLookupFindsPairings() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .lid,
            [
                "CREATE TABLE ZWAPHONENUMBERLIDPAIR (Z_PK INTEGER PRIMARY KEY, ZTIMESTAMP TIMESTAMP, ZLID VARCHAR, ZPHONENUMBER VARCHAR)",
                "CREATE TABLE ZWALIDPROPERTIES (Z_PK INTEGER PRIMARY KEY, ZDISPLAYNAME VARCHAR, ZLID VARCHAR, ZUSERNAME VARCHAR)",
                "INSERT INTO ZWAPHONENUMBERLIDPAIR VALUES (1, 0, '111222@lid', '12125550101@s.whatsapp.net')",
                "INSERT INTO ZWALIDPROPERTIES VALUES (1, 'Invented Name', '111222@lid', NULL)",
            ])

        // Without ExtChatDB the lookup still answers from LID.sqlite.
        let (alone, aloneError) = await call(
            fake.tools(), ToolCatalog.lidLookupName, ["value": .string("111222@lid")])
        #expect(!aloneError, Comment(rawValue: alone))
        #expect(alone.contains("phone 12125550101@s.whatsapp.net"))
        #expect(alone.contains("name Invented Name"))

        try fake.build(
            .extendedChat,
            [
                "CREATE TABLE contact_metadata (contact_metadata_id INTEGER PRIMARY KEY, contact_lid TEXT NOT NULL, contact_pn TEXT, contact_username TEXT, contact_push_name TEXT)",
                "INSERT INTO contact_metadata VALUES (1, '111222@lid', '12125550101', NULL, 'Invented Push')",
            ])
        // Looked up by the phone number this time, with no suffix.
        let (both, _) = await call(
            fake.tools(), ToolCatalog.lidLookupName, ["value": .string("12125550101")])
        #expect(both.contains("push name Invented Push"))
        #expect(both.contains("LID.ZWAPHONENUMBERLIDPAIR"))
        #expect(both.contains("ExtChatDB.contact_metadata"))
    }

    @Test("whatsapp_lookup_lid never treats % or _ as a wildcard and refuses a value with nothing before its @")
    func lidLookupHasNoWildcards() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .lid,
            [
                "CREATE TABLE ZWAPHONENUMBERLIDPAIR (Z_PK INTEGER PRIMARY KEY, ZTIMESTAMP TIMESTAMP, ZLID VARCHAR, ZPHONENUMBER VARCHAR)",
                "CREATE TABLE ZWALIDPROPERTIES (Z_PK INTEGER PRIMARY KEY, ZDISPLAYNAME VARCHAR, ZLID VARCHAR, ZUSERNAME VARCHAR)",
                "INSERT INTO ZWAPHONENUMBERLIDPAIR VALUES (1, 0, '111222@lid', '12125550101@s.whatsapp.net')",
            ])
        for value in ["%", "_", "1112_2", "111%"] {
            let (text, _) = await call(
                fake.tools(), ToolCatalog.lidLookupName, ["value": .string(value)])
            #expect(!text.contains("111222@lid"), Comment(rawValue: "\(value) matched"))
        }
        for value in ["@lid", "@"] {
            let (text, isError) = await call(
                fake.tools(), ToolCatalog.lidLookupName, ["value": .string(value)])
            #expect(isError, Comment(rawValue: value))
            #expect(text == "Argument 'value' is not valid: give a LID or a phone number", Comment(rawValue: text))
        }
        let (exact, _) = await call(
            fake.tools(), ToolCatalog.lidLookupName, ["value": .string("111222")])
        #expect(exact.contains("111222@lid"))
    }

    @Test("whatsapp_lookup_lid reports an extended-chat database it could not search")
    func lidLookupReportsSkippedSource() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .lid,
            [
                "CREATE TABLE ZWAPHONENUMBERLIDPAIR (Z_PK INTEGER PRIMARY KEY, ZTIMESTAMP TIMESTAMP, ZLID VARCHAR, ZPHONENUMBER VARCHAR)",
                "CREATE TABLE ZWALIDPROPERTIES (Z_PK INTEGER PRIMARY KEY, ZDISPLAYNAME VARCHAR, ZLID VARCHAR, ZUSERNAME VARCHAR)",
            ])
        try fake.make(.extendedChat)  // present, but without contact_metadata
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.lidLookupName, ["value": .string("1")])
        #expect(!isError)
        #expect(text.contains("NOTE: ExtChatDB.contact_metadata was not searched"))
    }

    @Test("whatsapp_lookup_lid says plainly when nothing was stored")
    func lidLookupWithNoMatch() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .lid,
            [
                "CREATE TABLE ZWAPHONENUMBERLIDPAIR (Z_PK INTEGER PRIMARY KEY, ZTIMESTAMP TIMESTAMP, ZLID VARCHAR, ZPHONENUMBER VARCHAR)",
                "CREATE TABLE ZWALIDPROPERTIES (Z_PK INTEGER PRIMARY KEY, ZDISPLAYNAME VARCHAR, ZLID VARCHAR, ZUSERNAME VARCHAR)",
            ])
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.lidLookupName, ["value": .string("999@lid")])
        #expect(!isError)
        #expect(text.contains("not proof that no pairing exists"))
    }

    @Test("whatsapp_list_channels and whatsapp_list_location_sharing read their tables")
    func channelsAndLocationAreListed() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .extendedChat,
            [
                "CREATE TABLE channel_metadata (channel_metadata_id INTEGER PRIMARY KEY, channel_jid TEXT NOT NULL, channel_name TEXT, added_by_lid TEXT, added_by_push_name TEXT)",
                "INSERT INTO channel_metadata VALUES (1, '120363111@newsletter', 'Invented Channel', NULL, 'Invented Adder')",
            ])
        try fake.build(
            .location,
            [
                "CREATE TABLE ZWALOCATIONSENDER (Z_PK INTEGER PRIMARY KEY, ZSEQUENCENUMBER INTEGER, ZENDDATE TIMESTAMP, ZTIMESTAMP TIMESTAMP, ZCHAT VARCHAR, ZPARTICIPANT VARCHAR, ZLOCATIONMESSAGE BLOB)",
                "CREATE TABLE ZWAFINALLOCATIONRECIPIENT (Z_PK INTEGER PRIMARY KEY, ZEXPIRATION TIMESTAMP, ZCHATJID VARCHAR, ZJID VARCHAR, ZMESSAGEID VARCHAR)",
                "INSERT INTO ZWALOCATIONSENDER VALUES (1, 4, \(reference(2026, 8, 7)), \(reference(2026, 8, 6)), '12125550101@s.whatsapp.net', NULL, x'0A0B')",
                "INSERT INTO ZWAFINALLOCATIONRECIPIENT VALUES (1, \(reference(2026, 8, 7)), '12125550101@s.whatsapp.net', '12125550102@s.whatsapp.net', 'M1')",
            ])
        let (channels, channelsError) = await call(
            fake.tools(), ToolCatalog.channelsName, ["name": .string("invented")])
        #expect(!channelsError, Comment(rawValue: channels))
        #expect(channels.contains("Invented Channel · 120363111@newsletter · added by Invented Adder"))

        let (location, locationError) = await call(
            fake.tools(), ToolCatalog.locationSharingName, [:])
        #expect(!locationError, Comment(rawValue: location))
        #expect(location.contains("shared in 12125550101@s.whatsapp.net"))
        #expect(location.contains("recipient 12125550102@s.whatsapp.net"))
    }

    @Test("A call list that stopped at its limit says there may be more, and how to get them")
    func cutCallListSaysSo() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try callHistory(fake)
        let (cut, cutError) = await call(fake.tools(), ToolCatalog.callsName, ["limit": .int(1)])
        #expect(!cutError, Comment(rawValue: cut))
        #expect(cut.hasPrefix("Showing 1–1 of 2 calls. Pass offset=1 for the next page."), Comment(rawValue: cut))

        let (next, _) = await call(
            fake.tools(), ToolCatalog.callsName, ["limit": .int(1), "offset": .int(1)])
        #expect(next.hasPrefix("Showing 2–2 of 2 calls. That is all."), Comment(rawValue: next))

        let (whole, _) = await call(fake.tools(), ToolCatalog.callsName, ["limit": .int(50)])
        #expect(!whole.contains("Showing"))
    }

    @Test("A channel list pages with offset, like every other listing")
    func cutChannelListSaysSo() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .extendedChat,
            [
                "CREATE TABLE channel_metadata (channel_metadata_id INTEGER PRIMARY KEY, channel_jid TEXT NOT NULL, channel_name TEXT, added_by_lid TEXT, added_by_push_name TEXT)",
                "INSERT INTO channel_metadata VALUES (1, '1@newsletter', 'Invented A', NULL, NULL), (2, '2@newsletter', 'Invented B', NULL, NULL)",
            ])
        let (cut, _) = await call(fake.tools(), ToolCatalog.channelsName, ["limit": .int(1)])
        #expect(cut.hasPrefix("Showing 1–1 of 2 channels. Pass offset=1 for the next page."), Comment(rawValue: cut))
        #expect(cut.contains("Invented A") && !cut.contains("Invented B"))
        let (next, _) = await call(
            fake.tools(), ToolCatalog.channelsName, ["limit": .int(1), "offset": .int(1)])
        #expect(next.contains("Invented B") && !next.contains("Invented A"))
    }

    @Test("Without a reader the domain tools say so instead of crashing")
    func readerIsOptional() async {
        let tools = WhatsAppTools(store: FakeWhatsAppStore(), calendar: Fixtures.calendar)
        let (_, isError) = await call(tools, ToolCatalog.callsName, [:])
        #expect(isError)
    }
}

@Suite("Blocked reads")
struct BlockedReadTests {

    private func container() throws -> FakeContainer {
        let fake = try FakeContainer()
        try fake.build(
            .extendedChat,
            [
                "CREATE TABLE feature_key_store (_id INTEGER PRIMARY KEY, key_id TEXT, key BLOB, key_type INTEGER)",
                "INSERT INTO feature_key_store VALUES (1, 'k1', x'DEADBEEF', 1)",
                "CREATE TABLE extended_media_item (row_id INTEGER PRIMARY KEY, media_key BLOB)",
                "CREATE TABLE orphan_message_store (row_id INTEGER PRIMARY KEY, orphan_content BLOB)",
                "CREATE TABLE channel_metadata (channel_metadata_id INTEGER PRIMARY KEY, channel_name TEXT)",
                "INSERT INTO channel_metadata VALUES (1, 'Invented')",
            ])
        try fake.build(
            .chatStorage, ["CREATE TABLE ZWAMEDIAITEM (Z_PK INTEGER PRIMARY KEY, ZMEDIAKEY BLOB)"])
        try fake.build(
            .localKeyValue,
            [
                "CREATE TABLE ZWAKEYVALUEELEMENT (Z_PK INTEGER PRIMARY KEY, ZKEY VARCHAR, ZNAMESPACE VARCHAR, ZVALUE BLOB)",
                "INSERT INTO ZWAKEYVALUEELEMENT VALUES (1, 'k', 'ns', x'0102')",
            ])
        return fake
    }

    @Test("Key material is refused however the statement reaches it")
    func keyMaterialIsRefused() async throws {
        let fake = try container()
        defer { fake.remove() }
        for (database, sql) in [
            ("ExtChatDB", "SELECT key FROM feature_key_store"),
            ("ExtChatDB", "SELECT hex(key) FROM feature_key_store"),
            ("ExtChatDB", "SELECT * FROM feature_key_store"),
            ("ExtChatDB", "SELECT count(*) FROM feature_key_store"),
            ("ExtChatDB", "SELECT (SELECT key FROM feature_key_store LIMIT 1)"),
            ("ExtChatDB", "WITH k AS (SELECT * FROM feature_key_store) SELECT * FROM k"),
            ("LocalKeyValue", "SELECT ZVALUE FROM ZWAKEYVALUEELEMENT"),
            ("LocalKeyValue", "SELECT hex(zvalue) FROM zwakeyvalueelement"),
            ("LocalKeyValue", "SELECT * FROM ZWAKEYVALUEELEMENT"),
            ("ExtChatDB", "SELECT hex(media_key) FROM extended_media_item"),
            ("ExtChatDB", "SELECT orphan_content FROM orphan_message_store"),
            ("ExtChatDB", "SELECT * FROM dbstat"),
            ("ChatStorage", "SELECT hex(ZMEDIAKEY) FROM ZWAMEDIAITEM"),
        ] {
            let (text, isError) = await call(
                fake.tools(), ToolCatalog.dbQueryName,
                ["db": .string(database), "sql": .string(sql)])
            #expect(isError, "\(sql) was allowed")
            #expect(text.contains("key material"), Comment(rawValue: "\(sql): \(text)"))
        }
    }

    /// Virtual tables the database does not declare expose SQLite's internals, not its rows:
    /// `dbstat` sizes pages, `json_each` and `pragma_*` run functions, and a library built with
    /// `SQLITE_ENABLE_DBPAGE_VTAB` would add `sqlite_dbpage`, the file's raw pages — key
    /// columns included, around every rule that names a column. The linked library has no
    /// `sqlite_dbpage` today, so that statement must fail either way: refused, or no such table.
    @Test("No column of an undeclared virtual table can be read")
    func undeclaredVirtualTablesAreRefused() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        let marker = "KEYMARK-0123456789-ABCDEF"
        try fake.build(
            .extendedChat,
            [
                "CREATE TABLE feature_key_store (_id INTEGER PRIMARY KEY, key BLOB)",
                "INSERT INTO feature_key_store VALUES (1, CAST('\(marker)' AS BLOB))",
            ])
        for sql in [
            "SELECT count(*) FROM sqlite_dbpage WHERE instr(data, CAST('\(marker)' AS BLOB)) > 0",
            "SELECT data FROM sqlite_dbpage",
            "SELECT name FROM dbstat",
            "SELECT value FROM json_each('[1]')",
            "SELECT name FROM pragma_table_info('feature_key_store')",
            "SELECT opcode FROM bytecode('SELECT 1')",
        ] {
            let (text, isError) = await call(
                fake.tools(), ToolCatalog.dbQueryName,
                ["db": .string("ExtChatDB"), "sql": .string(sql)])
            #expect(isError, "\(sql) was allowed")
            #expect(!text.contains(marker))
            // The statements the linked library can parse are refused by the policy itself,
            // not by a failure that happens to look like a refusal.
            if !sql.contains("sqlite_dbpage") {
                #expect(text.contains("does not declare"), Comment(rawValue: "\(sql): \(text)"))
            }
        }
    }

    @Test("A recursive CTE, which SQLite reports as a read of a table that is not declared, still works")
    func recursiveCTEStillWorks() async throws {
        let fake = try container()
        defer { fake.remove() }
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            [
                "db": .string("ExtChatDB"),
                "sql": .string(
                    "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5) "
                        + "SELECT count(*), max(i) FROM n"),
            ])
        #expect(!isError)
        #expect(text.contains("5\t5"))
    }

    @Test("Only tables the database declares are readable, and sqlite_master is one")
    func onlyDeclaredTablesAreReadable() async throws {
        let fake = try container()
        defer { fake.remove() }
        let (declared, declaredError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("ExtChatDB"), "sql": .string("SELECT channel_name FROM channel_metadata")])
        #expect(!declaredError)
        #expect(declared.contains("Invented"))

        let (master, masterError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("ExtChatDB"), "sql": .string("SELECT count(*) FROM sqlite_master")])
        #expect(!masterError)
        #expect(master.contains("\n4"))

        let (undeclared, undeclaredError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("ExtChatDB"), "sql": .string("SELECT * FROM not_a_table")])
        #expect(undeclaredError)
        #expect(!undeclared.isEmpty)
    }

    @Test("The rest of the same databases stays readable")
    func neighbouringColumnsStayReadable() async throws {
        let fake = try container()
        defer { fake.remove() }
        let (names, namesError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("LocalKeyValue"), "sql": .string("SELECT ZKEY, ZNAMESPACE FROM ZWAKEYVALUEELEMENT")])
        #expect(!namesError, Comment(rawValue: names))
        let (channels, channelsError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("ExtChatDB"), "sql": .string("SELECT channel_name FROM channel_metadata")])
        #expect(!channelsError, Comment(rawValue: channels))
        #expect(channels.contains("Invented"))
    }

    @Test("The blocked table is still visible to whatsapp_get_db_schema, so the structure can be read")
    func schemaStillShowsBlockedTable() async throws {
        let fake = try container()
        defer { fake.remove() }
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.dbSchemaName,
            ["db": .string("ExtChatDB"), "table": .string("feature_key_store")])
        #expect(!isError)
        #expect(text.contains("CREATE TABLE feature_key_store"))
    }
}

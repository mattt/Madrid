import Foundation
import SQLite3
import Testing

@testable import TypedStream
@testable import iMessage

@Suite(.serialized)
struct DatabaseTests {
    var db: Database = Fixtures.testDatabase

    @Test
    func testDatabaseNotFound() async throws {
        do {
            _ = try Database(path: "/nonexistent/path")
            Issue.record("Should have thrown an error")
        } catch Database.Error.databaseNotFound {
            // Expected error
        }
    }

    @Test
    func testFetchParticipantMatchesWholeEmailAddresses() throws {
        try db.execute(
            """
            INSERT INTO handle (id, uncanonicalized_id) VALUES
                ('A_B%@Example.com', NULL),
                ('prefixA_B%@example.com', NULL),
                ('AxB123@example.com', NULL),
                ('other@example.com', 'A_B%@EXAMPLE.COM'),
                ('CAFÉ@example.com', NULL);
            """
        )

        let handles = try db.fetchParticipant(matching: ["  a_b%@example.COM\n"])
        #expect(Set(handles) == ["A_B%@Example.com", "other@example.com"])
        #expect(try db.fetchParticipant(matching: ["café@example.com"]) == ["CAFÉ@example.com"])
    }

    @Test
    func testFetchParticipantWithPhoneAndEmailAliases() throws {
        try db.execute(
            """
            INSERT INTO handle (id, uncanonicalized_id) VALUES
                ('+12025550101', NULL),
                ('alternate@example.com', '(202) 555-0102');
            """
        )

        let phones = ["(202) 555-0101", "(202) 555-0102"]
        let phoneMatches = try db.fetchParticipant(matching: phones)
        #expect(Set(phoneMatches) == ["+12025550101", "alternate@example.com"])

        let allMatches = try db.fetchParticipant(matching: phones + ["PERSON@example.com"])
        #expect(Set(allMatches) == ["+12025550101", "alternate@example.com", "person@example.com"])
    }

    /// Adds invented handles, and returns the ones that match the aliases.
    private func participants(matching aliases: String...) throws -> Set<Account.Handle> {
        try db.execute(
            """
            DELETE FROM handle;
            INSERT INTO handle (id, uncanonicalized_id) VALUES
                ('+12025550101', NULL),
                ('+13035550101', NULL),
                ('+12025550142', '(202) 555-0142'),
                ('55501', NULL),
                ('155501', NULL),
                ('255501', NULL),
                ('person@example.com', NULL),
                ('12025550101@example.com', NULL),
                ('person@12025550101', NULL),
                ('100%_off', NULL);
            """
        )
        return Set(try db.fetchParticipant(matching: aliases))
    }

    @Test(arguments: ["(202) 555-0101", "202-555-0101", "+12025550101", "+1 (202) 555-0101", "12025550101", "2025550101"])
    func testFetchParticipantMatchesFormattedPhoneNumbers(_ alias: String) throws {
        #expect(try participants(matching: alias) == ["+12025550101"])
    }

    @Test
    func testFetchParticipantMatchesUncanonicalizedID() throws {
        #expect(try participants(matching: "(202) 555-0142") == ["+12025550142"])
    }

    @Test(
        arguments: [
            "%", "_", "%%", "%0101", "202555010_", "+1202555%", "100%", "%off",
            "\0", "\0\0", "\0+12025550101", "+12025550101\0", "+12025550101\01", "55501\0",
        ]
    )
    func testFetchParticipantTreatsCharactersAsLiteral(_ alias: String) throws {
        #expect(try participants(matching: alias).isEmpty)
    }

    @Test
    func testFetchParticipantMatchesLiteralWildcardCharacters() throws {
        #expect(try participants(matching: "100%_off") == ["100%_off"])
    }

    @Test
    func testFetchParticipantNeedsSevenDigitsForSuffixMatch() throws {
        #expect(try participants(matching: "1").isEmpty)
        #expect(try participants(matching: "550101").isEmpty)
        #expect(try participants(matching: "55-0101").isEmpty)
        #expect(try participants(matching: "+550101").isEmpty)
        // Seven digits can match in more than one area code.
        #expect(try participants(matching: "555-0101") == ["+12025550101", "+13035550101"])
        // Arabic-Indic digits are not a phone number in the form that Messages stores.
        #expect(try participants(matching: "٥٥٥٠١٠١").isEmpty)
    }

    @Test
    func testFetchParticipantMatchesShortCodesByEquality() throws {
        #expect(try participants(matching: "55501") == ["55501"])
        #expect(try participants(matching: "155501") == ["155501"])
    }

    @Test(arguments: ["example.com", ".com", "com", "n", "0101x", "x5550101"])
    func testFetchParticipantDoesNotMatchTextBySuffix(_ alias: String) throws {
        #expect(try participants(matching: alias).isEmpty)
    }

    @Test(arguments: ["", " ", "\n\t", "()", "-", "+"])
    func testFetchParticipantDoesNotMatchBlankAliases(_ alias: String) throws {
        #expect(try participants(matching: alias).isEmpty)
    }

    @Test
    func testFetchParticipantWithMixedAliases() throws {
        let matches = try participants(
            matching: "PERSON@example.com",
            "55501",
            "(202) 555-0101",
            "%",
            "",
            "example.com",
            "(202) 555-0142"
        )
        #expect(matches == ["person@example.com", "55501", "+12025550101", "+12025550142"])
    }

    @Test
    func testFetchChats() async throws {
        // Test basic fetch - should get both chats ordered by last message
        let chats = try db.fetchChats(limit: 10)
        #expect(chats.count == 2)
        #expect(chats[0].id.rawValue == "chat-guid-1")  // Most recent chat first
        #expect(chats[1].id.rawValue == "chat-guid-2")  // Older chat second

        // Test with date filter - should only get chat with recent messages
        let now = Date()
        let yesterday = now.addingTimeInterval(-86400)
        let filtered = try db.fetchChats(in: yesterday ..< now)
        #expect(filtered.count == 1)
        #expect(filtered.first?.id.rawValue == "chat-guid-1")

        // Test with older date range - should get the second chat
        let threeDaysAgo = now.addingTimeInterval(-86400 * 3)
        let twoDaysAgo = now.addingTimeInterval(-86400 * 2)
        let oldFiltered = try db.fetchChats(in: threeDaysAgo ..< twoDaysAgo)
        #expect(oldFiltered.count == 1)
        #expect(oldFiltered.first?.id.rawValue == "chat-guid-2")

        // Test with participants filter - should only match exact participant set
        let participants: Set<Account.Handle> = [
            "+1234567890",
            "person@example.com",
        ]
        let filteredChats = try db.fetchChats(with: participants)
        #expect(filteredChats.count == 1)
        #expect(filteredChats[0].id.rawValue == "chat-guid-1")

        // Test partial participant match - should not return chat-guid-1
        let partialMatch = try db.fetchChats(with: ["+1234567890", "third@example.com"])
        #expect(partialMatch.count == 1)
        #expect(partialMatch[0].id.rawValue == "chat-guid-2")

        // Test with non-matching participants
        let nonMatching = try db.fetchChats(with: [
            "nonexistent@example.com"
        ])
        #expect(nonMatching.isEmpty)
    }

    @Test
    func testFetchMessages() async throws {
        let chatId: Chat.ID = "chat-guid-1"

        // Test fetch by chat
        let chatMessages = try db.fetchMessages(for: chatId, limit: 10).sorted()
        #expect(chatMessages.count == 3)

        #expect(chatMessages[0].id.rawValue == "msg-guid-1")
        #expect(chatMessages[0].text == "Hello!")
        #expect(chatMessages[0].readAt == nil)
        #expect(chatMessages[0].isRead == false)

        #expect(chatMessages[1].id.rawValue == "msg-guid-2")
        #expect(chatMessages[1].text == "Hi there")
        #expect(chatMessages[1].readAt != nil)
        #expect(chatMessages[1].isRead == true)

        #expect(chatMessages[2].id.rawValue == "msg-guid-3")
        #expect(chatMessages[2].text == "Hello")
        #expect(chatMessages[2].readAt != nil)
        #expect(chatMessages[2].isRead == true)

        // Test fetch by participants
        let participants: Set<Account.Handle> = [
            "+1234567890",
            "person@example.com",
        ]
        let participantMessages = try db.fetchMessages(with: participants)
        #expect(participantMessages.count == 4)
        #expect(participantMessages.contains { $0.sender?.rawValue == "+1234567890" })
        #expect(participantMessages.contains { $0.sender?.rawValue == "person@example.com" })
        // The current user's reply in the chat with these participants is included too.
        #expect(participantMessages.contains { $0.id.rawValue == "msg-guid-2" && $0.isFromMe })

        // Test with date range
        let yesterday = Date().addingTimeInterval(-86400)
        let today = Date()
        let rangeMessages = try db.fetchMessages(
            for: chatId,
            in: yesterday ..< today
        )
        #expect(!rangeMessages.isEmpty)
    }

    @Test
    func testFetchMessagesByParticipant() async throws {
        let handle: Account.Handle = "+1234567890"

        // Test basic fetch: the handle's own messages,
        // plus the current user's message in the chat with that handle
        let messages = try db.fetchMessages(with: [handle], limit: 10)
        #expect(messages.count == 3)
        #expect(messages.map(\.id.rawValue) == ["msg-guid-2", "msg-guid-1", "msg-guid-4"])

        #expect(messages[0].isFromMe == true)
        #expect(messages[0].sender == nil)
        #expect(messages[0].chatID?.rawValue == "chat-guid-1")

        #expect(messages[1].text == "Hello!")
        #expect(messages[1].isFromMe == false)
        #expect(messages[1].isRead == false)
        #expect(messages[1].readAt == nil)
        #expect(messages[1].sender?.rawValue == "+1234567890")
        #expect(messages[1].chatID?.rawValue == "chat-guid-1")

        #expect(messages[2].chatID?.rawValue == "chat-guid-2")

        // Test with date range
        let yesterday = Date().addingTimeInterval(-86400)
        let today = Date()
        let rangeMessages = try db.fetchMessages(
            with: [handle],
            in: yesterday ..< today
        )
        #expect(!rangeMessages.isEmpty)
    }

    @Test
    func testFetchWithDefaultPredicates() async throws {
        let chats = try db.fetch(Database.ChatFetchRequest())
        #expect(chats.count == 2)

        let messages = try db.fetch(Database.MessageFetchRequest())
        #expect(messages.count == 5)
    }

    @Test
    func testMessageFetchRequestSortAndPagination() async throws {
        let request = Database.MessageFetchRequest(
            predicate: .all,
            sortDescriptors: [
                .date(.ascending),
                .id(.ascending),
            ],
            limit: 2,
            offset: 1
        )

        let messages = try db.fetch(request)
        #expect(messages.count == 2)
        #expect(messages[0].id.rawValue == "msg-guid-5")
        #expect(messages[1].id.rawValue == "msg-guid-1")
    }

    @Test
    func testMessagePredicateComposition() async throws {
        let request = Database.MessageFetchRequest(
            predicate: .or([
                .chatID("chat-guid-2"),
                .participantHandles(["person@example.com"]),
            ]),
            limit: 10
        )

        let messages = try db.fetch(request)
        let messageIDs = Set(messages.map(\.id.rawValue))
        // msg-guid-2 is the current user's message in the chat with person@example.com.
        #expect(messageIDs == ["msg-guid-2", "msg-guid-3", "msg-guid-4", "msg-guid-5"])
    }

    @Test
    func testMessagesReportTheirChat() async throws {
        // Plain fetch: the chat is looked up per message.
        let allMessages = try db.fetch(
            Database.MessageFetchRequest(sortDescriptors: [.id(.ascending)], limit: 10)
        )
        #expect(
            allMessages.map(\.chatID?.rawValue) == [
                "chat-guid-1", "chat-guid-1", "chat-guid-1", "chat-guid-2", "chat-guid-2",
            ]
        )

        // Chat-scoped fetch: the joined chat is reported.
        let chatMessages = try db.fetch(
            Database.MessageFetchRequest(predicate: .chatID("chat-guid-2"), limit: 10)
        )
        #expect(chatMessages.count == 2)
        #expect(chatMessages.allSatisfy { $0.chatID?.rawValue == "chat-guid-2" })

        // A message that is not linked to any chat has no chat identifier.
        try db.execute(
            """
                INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, date, is_from_me, date_read, service)
                VALUES (6, 'msg-guid-6', 'Orphan', NULL, 1, \(Date().nanosecondsSinceReferenceDate ?? 0), 0, 0, 'iMessage');
            """
        )
        let orphan = try db.fetch(
            Database.MessageFetchRequest(predicate: .participantHandles(["+1234567890"]), limit: 10)
        ).first { $0.id.rawValue == "msg-guid-6" }
        #expect(orphan != nil)
        #expect(orphan?.chatID == nil)
    }

    @Test
    func testParticipantPredicateIncludesOwnMessagesInChat() async throws {
        // A message sent by the current user from another device:
        // no handle at all (chat.db stores 0), only a chat membership.
        try db.execute(
            """
                INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, date, is_from_me, date_read, service)
                VALUES (6, 'msg-guid-6', 'Sent from my phone', NULL, 0, \(Date().nanosecondsSinceReferenceDate ?? 0), 1, 0, 'iMessage');
                INSERT INTO chat_message_join (chat_id, message_id) VALUES (2, 6);
            """
        )

        func ids(with handles: Set<Account.Handle>) throws -> Set<String> {
            let request = Database.MessageFetchRequest(
                predicate: .participantHandles(handles),
                limit: 10
            )
            return Set(try db.fetch(request).map(\.id.rawValue))
        }

        // third@example.com only takes part in chat 2:
        // their own message, and mine in that chat — not my message in chat 1.
        #expect(try ids(with: ["third@example.com"]) == ["msg-guid-5", "msg-guid-6"])

        // +1234567890 takes part in both chats: their messages and mine in either chat,
        // but not what person@example.com wrote in chat 1.
        #expect(
            try ids(with: ["+1234567890"]) == ["msg-guid-1", "msg-guid-2", "msg-guid-4", "msg-guid-6"]
        )

        // person@example.com only takes part in chat 1.
        #expect(try ids(with: ["person@example.com"]) == ["msg-guid-2", "msg-guid-3"])

        // Combined with a chat predicate,
        // the join path reports the right chat.
        let inChat2 = try db.fetch(
            Database.MessageFetchRequest(
                predicate: .and([
                    .chatID("chat-guid-2"),
                    .participantHandles(["+1234567890"]),
                ]),
                limit: 10
            )
        )
        #expect(Set(inChat2.map(\.id.rawValue)) == ["msg-guid-4", "msg-guid-6"])
        #expect(inChat2.allSatisfy { $0.chatID?.rawValue == "chat-guid-2" })
    }

    @Test
    func testFetchChatByID() async throws {
        let chats = try db.fetch(
            Database.ChatFetchRequest(predicate: .id("chat-guid-2"), limit: 10)
        )
        #expect(chats.count == 1)
        #expect(chats[0].id.rawValue == "chat-guid-2")
        #expect(chats[0].displayName == "Another Group")
        #expect(Set(chats[0].participants.map(\.rawValue)) == ["+1234567890", "third@example.com"])

        let missing = try db.fetch(
            Database.ChatFetchRequest(predicate: .id("no-such-chat"), limit: 10)
        )
        #expect(missing.isEmpty)

        let several = try db.fetch(
            Database.ChatFetchRequest(
                predicate: .or([.id("chat-guid-1"), .id("chat-guid-2")]),
                sortDescriptors: [.id(.ascending)],
                limit: 10
            )
        )
        #expect(several.map(\.id.rawValue) == ["chat-guid-1", "chat-guid-2"])
    }

    @Test
    func testChatParticipantMatchModes() async throws {
        let anyMatchRequest = Database.ChatFetchRequest(
            predicate: .participantHandles(["+1234567890", "third@example.com"], match: .any),
            limit: 10
        )
        let anyMatch = try db.fetch(anyMatchRequest)
        #expect(Set(anyMatch.map(\.id.rawValue)) == ["chat-guid-1", "chat-guid-2"])

        let allMatchRequest = Database.ChatFetchRequest(
            predicate: .participantHandles(["+1234567890", "third@example.com"], match: .all),
            limit: 10
        )
        let allMatch = try db.fetch(allMatchRequest)
        #expect(allMatch.count == 1)
        #expect(allMatch[0].id.rawValue == "chat-guid-2")
    }

    @Test
    func testPredicateEmptyCompoundSemantics() async throws {
        let allMessages = try db.fetch(
            Database.MessageFetchRequest(predicate: .and([]), limit: 10)
        )
        #expect(allMessages.count == 5)

        let noMessages = try db.fetch(
            Database.MessageFetchRequest(predicate: .or([]), limit: 10)
        )
        #expect(noMessages.isEmpty)

        let orWithAllMessages = try db.fetch(
            Database.MessageFetchRequest(
                predicate: .or([
                    .all,
                    .chatID("chat-guid-1"),
                ]),
                limit: 10
            )
        )
        #expect(orWithAllMessages.count == 5)

        let orWithAllChats = try db.fetch(
            Database.ChatFetchRequest(
                predicate: .or([
                    .all,
                    .participantHandles(["nonexistent@example.com"], match: .all),
                ]),
                limit: 10
            )
        )
        #expect(orWithAllChats.count == 2)

        let nestedOrWithAllMessages = try db.fetch(
            Database.MessageFetchRequest(
                predicate: .or([
                    .and([]),
                    .chatID("chat-guid-1"),
                ]),
                limit: 10
            )
        )
        #expect(nestedOrWithAllMessages.count == 5)

        let nestedOrWithAllChats = try db.fetch(
            Database.ChatFetchRequest(
                predicate: .or([
                    .and([.all]),
                    .none,
                ]),
                limit: 10
            )
        )
        #expect(nestedOrWithAllChats.count == 2)
    }

    @Test
    func testOrWithMatchAllDoesNotDuplicateMessagesFromChatJoinRows() async throws {
        // Create a duplicate chat join row for one message.
        try db.execute(
            """
                INSERT INTO chat_message_join (chat_id, message_id)
                VALUES (2, 1);
            """
        )

        let allMessages = try db.fetch(
            Database.MessageFetchRequest(
                predicate: .all,
                sortDescriptors: [.id(.ascending)],
                limit: 20
            )
        )
        #expect(allMessages.count == 5)

        let orWithAll = try db.fetch(
            Database.MessageFetchRequest(
                predicate: .or([
                    .all,
                    .chatID("chat-guid-1"),
                ]),
                sortDescriptors: [.id(.ascending)],
                limit: 20
            )
        )

        #expect(orWithAll.count == 5)
        #expect(Set(orWithAll.map(\.id)) == Set(allMessages.map(\.id)))
    }

    @Test
    func testLegacyWrappersMatchTypedRequests() async throws {
        let legacyMessages = try db.fetchMessages(
            for: "chat-guid-1",
            with: ["+1234567890", "person@example.com"],
            limit: 10
        )
        let requestMessages = try db.fetch(
            Database.MessageFetchRequest(
                predicate: .and([
                    .chatID("chat-guid-1"),
                    .participantHandles(["+1234567890", "person@example.com"]),
                ]),
                limit: 10
            )
        )
        #expect(legacyMessages.map(\.id) == requestMessages.map(\.id))

        let legacyChats = try db.fetchChats(
            with: ["+1234567890", "person@example.com"],
            limit: 10
        )
        let requestChats = try db.fetch(
            Database.ChatFetchRequest(
                predicate: .participantHandles(["+1234567890", "person@example.com"], match: .all),
                limit: 10
            )
        )
        #expect(legacyChats.map(\.id) == requestChats.map(\.id))
    }

    @Test
    func testInvalidPaginationThrows() async throws {
        do {
            _ = try db.fetch(
                Database.MessageFetchRequest(limit: -1)
            )
            Issue.record("Expected negative limit to throw")
        } catch Database.Error.queryError {
            // Expected.
        }
    }

    @Test("Query that fails mid-iteration throws instead of returning partial results")
    func stepErrorMidIterationThrows() throws {
        let db = try Database.inMemory()
        // The second row overflows `abs`, so `sqlite3_step` returns an error
        // after one row has already been produced.
        let query = """
            SELECT CASE WHEN x = 2 THEN abs(-9223372036854775808) ELSE x END
            FROM (SELECT 1 AS x UNION ALL SELECT 2)
            """
        #expect(throws: Database.Error.self) {
            try db.execute(query) { statement in
                sqlite3_column_int64(statement, 0)
            }
        }
    }
}

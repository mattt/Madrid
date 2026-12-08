import Foundation
import Testing

@testable import iMessage

@Suite
struct MessageTextTests {
    static let part = NSAttributedString.Key("__kIMMessagePartAttributeName")
    static let link = NSAttributedString.Key("__kIMLinkAttributeName")
    static let transfer = NSAttributedString.Key("__kIMFileTransferGUIDAttributeName")

    static let texts = [
        "Hello",
        "👍",
        "?",
        "!!",
        "DNS is down",
        "GREAT PLANS",
        "Attribute it to me",
        "__kindly",
        " \n ",
        "Two\nlines",
        "\u{FFFC}",
        "",
    ]

    /// Returns the text that `Database.fetch` reads
    /// for a message that has only an archive of `body`.
    func text(of body: NSAttributedString) throws -> String? {
        let archive = NSArchiver.archivedData(withRootObject: body)
        let hex = archive.map { String(format: "%02X", $0) }.joined()

        let db = Fixtures.testDatabase
        try db.execute(
            """
            INSERT INTO message (guid, text, attributedBody, date, is_from_me)
            VALUES ('archived', NULL, X'\(hex)', 0, 0);
            """
        )
        let messages = try db.fetch(Database.MessageFetchRequest())
        return messages.first { $0.id.rawValue == "archived" }?.text
    }

    @Test(arguments: texts)
    func readsTextUnchanged(_ text: String) throws {
        let body = NSAttributedString(string: text, attributes: [Self.part: 0])
        #expect(try self.text(of: body) == text)
        #expect(try self.text(of: NSMutableAttributedString(attributedString: body)) == text)
        #expect(try self.text(of: NSAttributedString(string: text)) == text)
    }

    @Test(arguments: texts)
    func ignoresStringAttributes(_ text: String) throws {
        let body = NSAttributedString(
            string: text,
            attributes: [Self.part: 0, Self.link: "https://example.com/x"]
        )
        #expect(try self.text(of: body) == text)
    }

    /// Lengths on each side of the changes in how a typed stream encodes them.
    @Test(arguments: [127, 128, 146, 255, 256, 32_767, 32_768, 65_535, 65_536])
    func readsLongText(_ length: Int) throws {
        let text = String(repeating: "x", count: length)
        let body = NSAttributedString(
            string: text,
            attributes: [Self.part: 0, Self.link: "https://example.com/x"]
        )
        // Compare as a Boolean to keep long strings out of the test output.
        let isEqual = try self.text(of: body) == text
        #expect(isEqual)
    }

    @Test
    func readsTextWithSeveralRuns() throws {
        let body = NSMutableAttributedString()
        for index in 0 ..< 200 {
            // Runs repeat some attribute keys and values and introduce others,
            // so the stream has both new and shared objects.
            body.append(
                NSAttributedString(
                    string: "Part \(index) 👍\n",
                    attributes: [Self.part: index % 3, Self.link: "https://example.com/\(index % 50)"]
                )
            )
        }
        #expect(try text(of: body) == body.string)
    }

    @Test
    func readsTextSharedWithAnAttribute() throws {
        let url = "https://example.com/x"
        let shared = NSString(string: url)
        let body = NSAttributedString(string: shared as String, attributes: [Self.part: 0, Self.link: shared])

        // The archive stores the string once, and the attribute refers to it.
        let archive = NSArchiver.archivedData(withRootObject: body)
        try #require(String(decoding: archive, as: UTF8.self).components(separatedBy: url).count == 2)

        #expect(try text(of: body) == url)
    }

    @Test
    func readsAttachmentAsObjectReplacementCharacter() throws {
        let body = NSMutableAttributedString(
            string: "\u{FFFC}",
            attributes: [Self.part: 0, Self.transfer: "at_0_00000000-0000-0000-0000-000000000000"]
        )
        #expect(try text(of: body) == "\u{FFFC}")

        body.append(NSAttributedString(string: "Look!", attributes: [Self.part: 1]))
        #expect(try text(of: body) == "\u{FFFC}Look!")
    }

    /// The decoder throws an error for this attribute, which comes after the text.
    @Test
    func readsTextBeforeAnUnreadableAttribute() throws {
        let body = NSAttributedString(
            string: "Hello",
            attributes: [NSAttributedString.Key("number"): NSNumber(value: Float(0.25))]
        )
        #expect(try text(of: body) == "Hello")
    }
}

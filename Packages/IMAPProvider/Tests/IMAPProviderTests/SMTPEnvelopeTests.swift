import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// The envelope is read back from the message `MIMEWriter` wrote, so every recipient must survive its headers.
struct SMTPEnvelopeTests {
    @Test func everyRecipientOfAWrittenMessageIsInTheEnvelope() throws {
        let people =
            [
                Contact(name: "כהן, יעל", address: "yael@example.co.il"),
                Contact(name: "Levi, Dana \"DL\"", address: "dana@example.com"),
                Contact(name: "山田, 太郎 <taro>", address: "taro@example.jp"),
                Contact(name: nil, address: "plain@example.com"),
            ] + (1...40).map { Contact(name: "נמען, מספר \($0)", address: "person\($0)@example.com") }
        let draft = Draft(
            accountID: AccountID(rawValue: "a"), to: Array(people.prefix(20)),
            cc: Array(people.dropFirst(20).dropLast(5)),
            bcc: Array(people.suffix(5)), subject: "שלום", body: MessageBody(html: "<div>Hi</div>", plain: "Hi"))
        let raw = MIMEWriter.message(
            for: draft, from: Contact(name: "אבי, שלי", address: "me@icloud.com"),
            date: Date(timeIntervalSince1970: 0), messageID: "m1@goodmail.app")

        let envelope = try #require(SMTPEnvelope(raw))
        #expect(envelope.from == "me@icloud.com")
        #expect(envelope.recipients == people.map(\.address))
        let sent = String(decoding: envelope.message, as: UTF8.self)
        #expect(!sent.contains("Bcc:"))
        #expect(people.suffix(5).allSatisfy { !sent.contains($0.address) }, "no line of the Bcc header is left behind")
        #expect(sent.contains("person30@example.com"), "the Cc header before it is whole")
    }
}

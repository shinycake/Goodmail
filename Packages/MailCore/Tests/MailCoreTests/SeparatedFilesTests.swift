import Foundation
import Testing

@testable import MailCore

/// A written message taken apart for a provider that adds a large message's files one by one.
struct SeparatedFilesTests {
    private let png = Data([0x89, 0x50, 0x4E, 0x47])
    private let pdf = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0) })

    private func written(_ draft: Draft) -> Data {
        MIMEWriter.message(
            for: draft, from: Contact(name: "Me", address: "me@example.com"), date: Date(timeIntervalSince1970: 0),
            in: .gmt, messageID: "id1@goodmail.app", boundary: "B")
    }

    private var draft: Draft {
        var draft = Draft(
            accountID: AccountID(rawValue: "a"), to: [Contact(name: nil, address: "dana@example.com")],
            subject: "Plan", body: MessageBody(html: "<div>Here</div>", plain: "Here"),
            quote: MessageBody(html: "<blockquote><img src=\"cid:logo\">old</blockquote>", plain: "> old"))
        draft.inlineImages = [
            DraftAttachment(filename: "logo.png", mimeType: "image/png", content: .data(png), contentID: "logo")
        ]
        draft.attachments = [
            DraftAttachment(filename: "Plan Q3 — סיכום.pdf", mimeType: "application/pdf", data: pdf),
            DraftAttachment(filename: "notes.txt", mimeType: "text/plain", data: Data("hi\r\n".utf8)),
        ]
        return draft
    }

    @Test func theFilesComeOutWithWhatAddsThemBack() throws {
        let (_, files) = MIMEWriter.separatingFiles(written(draft))
        #expect(files.map(\.filename) == ["logo.png", "Plan Q3 — סיכום.pdf", "notes.txt"])
        #expect(files.map(\.mimeType) == ["image/png", "application/pdf", "text/plain"])
        #expect(files.map(\.data) == [png, pdf, Data("hi\r\n".utf8)])
        #expect(files.map(\.contentID) == ["logo", nil, nil])
        #expect(files.map(\.isInline) == [true, false, false])
    }

    @Test func whatIsLeftIsTheSameMessageWithoutThem() throws {
        let raw = written(draft)
        let (message, _) = MIMEWriter.separatingFiles(raw)
        let left = MIMEPart(parsing: message)
        let whole = MIMEPart(parsing: raw)
        #expect(left.header("Message-ID") == whole.header("Message-ID"))
        #expect(left.header("Subject") == whole.header("Subject"))
        #expect(left.content().body == whole.content().body)
        #expect(left.content().attachments.isEmpty)
        #expect(left.parts.map(\.mimeType) == ["multipart/alternative"])
        #expect(left.parts[0].parts.map(\.mimeType) == ["text/plain", "multipart/related"])
        #expect(left.parts[0].parts[1].parts.map(\.mimeType) == ["text/html"])
        #expect(message.count < 2000)
    }

    @Test func aMessageWithNoFilesIsLeftAsItIs() {
        var draft = draft
        draft.attachments = []
        draft.inlineImages = []
        let raw = written(draft)
        let (message, files) = MIMEWriter.separatingFiles(raw)
        #expect(files.isEmpty)
        #expect(MIMEPart(parsing: message).content().body == MIMEPart(parsing: raw).content().body)
    }
}

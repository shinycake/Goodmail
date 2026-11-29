import Foundation
import MailCore
import Testing

@testable import MailStore

/// A reply or forward sends the pictures its quote shows inside the message, fetched as it goes.
struct QuotedPictureSendTests {
    private let bench: SendBench
    private var server: FakeMailServer { bench.server }

    init() throws {
        bench = try SendBench()
    }

    /// A reply whose quote shows the picture of `original` that `token` fetches; `nil` for one that is gone.
    private func reply(showing token: String?) -> Draft {
        let original = Message.ID(accountID: bench.account, messageID: "m1")
        let logo = Attachment(
            id: "2", filename: "logo.png", mimeType: "image/png", size: 5, contentID: "logo@example", isInline: true,
            fetchToken: token)
        var draft = bench.draft()
        draft.quote = MessageBody(html: "<blockquote><img src=\"cid:logo@example\">old</blockquote>", plain: "> old")
        draft.inlineImages = [
            DraftAttachment(
                filename: logo.filename, mimeType: logo.mimeType, content: .forwarded(logo, in: original),
                contentID: logo.contentID)
        ]
        return draft
    }

    private func pictures(in raw: Data) -> [MIMEPart] {
        MIMEPart(parsing: raw).parts.last?.parts.dropFirst().map(\.self) ?? []
    }

    @Test func aQuotedPictureIsFetchedAndSentBesideTheHTMLThatShowsIt() async throws {
        try await bench.commands().send(reply(showing: "att-1"), after: .zero)
        #expect(try await bench.deliver().count == 1)
        let sent = MIMEPart(parsing: server.sent[0].raw)
        #expect(sent.parts.map(\.mimeType) == ["text/plain", "multipart/related"])
        let picture = try #require(pictures(in: server.sent[0].raw).first)
        #expect(picture.header("Content-ID") == "<logo@example>")
        #expect(picture.data == Data("m1/att-1".utf8))
    }

    @Test func aQuotedPictureThatIsGoneDoesNotHoldTheMessageBack() async throws {
        try await bench.commands().send(reply(showing: nil), after: .zero)
        #expect(try await bench.deliver().count == 1)
        #expect(MIMEPart(parsing: server.sent[0].raw).parts.map(\.mimeType) == ["text/plain", "text/html"])
        #expect(try await bench.failures().isEmpty)
    }

    /// A picture is part of the quote's looks; one that can't be had is no reason for the reply to wait forever.
    @Test func aQuotedPictureTheProviderWillNotGiveDoesNotHoldTheMessageBack() async throws {
        try await bench.commands().send(reply(showing: "refused"), after: .zero)
        #expect(try await bench.deliver().count == 1)
        #expect(MIMEPart(parsing: server.sent[0].raw).parts.map(\.mimeType) == ["text/plain", "text/html"])
    }

    /// Outlook takes 3 MB: a reply to a message of screenshots is saved without them, not refused.
    @Test func aReplyTooBigForTheProviderIsWrittenWithoutItsQuotedPictures() async throws {
        try await bench.commands().saveDraft(reply(showing: "att-1"))
        try await bench.deliver()
        let whole = try #require(server.drafts["d1"]).raw
        #expect(MIMEPart(parsing: whole).parts.map(\.mimeType) == ["text/plain", "multipart/related"])

        server.take(atMost: whole.count - 1)
        try await bench.commands().saveDraft(reply(showing: "att-1"))
        try await bench.deliver()
        let fitted = try #require(server.drafts["d2"]).raw
        #expect(MIMEPart(parsing: fitted).parts.map(\.mimeType) == ["text/plain", "text/html"])
        #expect(try await bench.failures().isEmpty)
    }

    @Test func aPictureWhoseQuoteWasTakenOutIsNotFetched() async throws {
        var draft = reply(showing: "att-1")
        draft.quote = nil
        try await bench.commands().send(draft, after: .zero)
        #expect(try await bench.deliver().count == 1)
        #expect(server.fileRequests.isEmpty)
    }

    /// A reply is saved again each time its writer pauses; the pictures are downloaded for the first save only.
    @Test func savingAReplyAgainAndSendingItFetchesItsPicturesOnce() async throws {
        let sender = bench.sender()
        var draft = reply(showing: "att-1")
        for words in ["Th", "Thanks", "Thanks!"] {
            draft.body = MessageBody(html: "<div>\(words)</div>", plain: words)
            try await bench.commands().saveDraft(draft)
            try await bench.deliver(with: sender)
        }
        try await bench.commands().send(draft, after: .zero)
        #expect(try await bench.deliver(with: sender).count == 1)
        #expect(server.fileRequests == ["att-1"])
        #expect(pictures(in: server.sent[0].raw).first?.data == Data("m1/att-1".utf8))

        try await bench.commands().send(reply(showing: "att-2"), after: .zero)
        try await bench.deliver(with: sender)
        #expect(server.fileRequests == ["att-1", "att-2"], "another draft's pictures are its own")
    }
}

/// A draft opened from the provider's Drafts has its files on the saved copy, which every save replaces.
struct ReopenedDraftFileTests {
    private let bench: SendBench
    private var server: FakeMailServer { bench.server }

    init() throws {
        bench = try SendBench()
    }

    /// A draft saved with the provider, by another app, with a file and a picture, opened to edit.
    private func reopened() async throws -> Draft {
        let saved = try #require(try await server.saveDraft(Data(), inThread: "t1", replacing: nil))
        var message = Message(
            id: saved, threadID: "t1", from: Contact(name: nil, address: "me@example.com"),
            to: [Contact(name: nil, address: "dana@example.com")], subject: "Plan",
            date: Date(timeIntervalSince1970: 0),
            body: MessageBody(html: "<div>Draft</div><div class=\"gmail_quote\"><img src=\"cid:logo\">old</div>"))
        message.attachments = [
            Attachment(id: "2", filename: "plan.pdf", mimeType: "application/pdf", size: 5, fetchToken: "file"),
            Attachment(
                id: "3", filename: "logo.png", mimeType: "image/png", size: 5, contentID: "logo", isInline: true,
                fetchToken: "picture"),
        ]
        return Draft.editing(message)
    }

    private func files(in raw: Data) -> [String: Data] {
        let message = MIMEPart(parsing: raw)
        return Dictionary(
            message.content().attachments.map { ($0.filename, message.part(withID: $0.id)?.data ?? Data()) },
            uniquingKeysWith: { first, _ in first })
    }

    private let expected = ["plan.pdf": Data("d1/file".utf8), "logo.png": Data("d1/picture".utf8)]

    @Test func itsFilesStillGoAfterItWasSavedAgain() async throws {
        var draft = try await reopened()
        let sender = bench.sender()
        for words in ["Dra", "Draft!"] {
            draft.body = MessageBody(html: "<div>\(words)</div>", plain: words)
            try await bench.commands().saveDraft(draft)
            try await bench.deliver(with: sender)
        }
        try await bench.commands().send(draft, after: .zero)
        #expect(try await bench.deliver(with: sender).count == 1)
        #expect(files(in: server.sent[0].raw) == expected)
        #expect(
            server.fileRequests.sorted() == ["file", "picture"],
            "each fetched once, before the first save replaced the copy")
    }

    /// A launch later, or after another draft was written in between, nothing fetched is still held; the files
    /// are read from the newest saved copy.
    @Test func itsFilesAreReadFromTheNewestCopyOnALaterLaunch() async throws {
        var draft = try await reopened()
        try await bench.commands().saveDraft(draft)
        try await bench.deliver()
        draft.body = MessageBody(html: "<div>Draft!</div>", plain: "Draft!")
        try await bench.commands().saveDraft(draft)
        try await bench.deliver()
        #expect(Array(server.drafts.keys) == ["d3"])
        #expect(files(in: try #require(server.drafts["d3"]).raw) == expected)

        try await bench.commands().send(draft, after: .zero)
        #expect(try await bench.deliver().count == 1)
        #expect(files(in: server.sent[0].raw) == expected)
        #expect(try await bench.failures().isEmpty)
    }

    /// Exchange hands a draft back as a message it wrote out again; the files are found by name and Content-ID.
    @Test func itsFilesAreFoundInACopyTheServiceWroteOutAgain() async throws {
        server.rewriteDrafts()
        var draft = try await reopened()
        try await bench.commands().saveDraft(draft)
        try await bench.deliver()
        draft.body = MessageBody(html: "<div>Draft!</div>", plain: "Draft!")
        try await bench.commands().send(draft, after: .zero)
        #expect(try await bench.deliver().count == 1)
        #expect(files(in: server.sent[0].raw) == expected)
    }

    /// Throwing a draft away writes nothing, so nothing of it is downloaded first.
    @Test func throwingItAwayFetchesNothing() async throws {
        let draft = try await reopened()
        try await bench.commands().saveDraft(draft)
        try await bench.deliver()
        let fetched = server.fileRequests
        try await bench.commands().deleteDraft(draft)
        #expect(try await bench.deliver().count == 1)
        #expect(server.drafts.isEmpty)
        #expect(server.fileRequests == fetched)
        #expect(server.sourceRequests.isEmpty)
        #expect(try await bench.failures().isEmpty)
    }

    @Test func aDraftDeletedElsewhereFailsWithItsFilesGone() async throws {
        let draft = try await reopened()
        try await bench.commands().saveDraft(draft)
        try await bench.deliver()
        try await server.deleteDraft(Message.ID(accountID: bench.account, messageID: "d2"))
        try await bench.commands().send(draft, after: .zero)
        #expect(try await bench.deliver().isEmpty)
        #expect(try await bench.failures() == [.forwardedAttachmentMissing])
    }
}

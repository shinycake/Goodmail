import Foundation
import MailCore
import Synchronization
import Testing

@testable import OutlookProvider

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// A message over Graph's 4 MB request is made as a draft from its MIME without the files, given each file on its
/// own, and sent.
struct OutlookLargeMessageTests {
    private static let large = Data(
        (0..<(OutlookClient.uploadSessionThreshold + 400_000)).map { UInt8(truncatingIfNeeded: $0) })

    /// A reply with a large file, a small one and a picture its quote shows.
    private static let raw: Data = {
        var draft = Draft(
            accountID: AccountID(rawValue: "o1"), to: [Contact(name: nil, address: "dana@example.com")],
            subject: "Footage", body: MessageBody(html: "<div>Here</div>", plain: "Here"),
            quote: MessageBody(html: "<blockquote><img src=\"cid:logo\">old</blockquote>", plain: "> old"))
        draft.inlineImages = [
            DraftAttachment(
                filename: "logo.png", mimeType: "image/png", content: .data(Data([1, 2])), contentID: "logo")
        ]
        draft.attachments = [
            DraftAttachment(filename: "clip.mov", mimeType: "video/quicktime", data: large),
            DraftAttachment(filename: "notes.txt", mimeType: "text/plain", data: Data("hi".utf8)),
        ]
        return MIMEWriter.message(
            for: draft, from: Contact(name: nil, address: "me@outlook.com"), date: Date(timeIntervalSince1970: 0),
            messageID: "id1@goodmail.app")
    }()

    private static func mailbox(_ request: URLRequest) -> String? {
        if request.url?.host() == "outlook.office.com" { return "empty-page" }
        switch (request.httpMethod ?? "", request.graphPath) {
        case ("POST", "me/messages"): return "created-draft"
        case ("POST", "me/messages/AADraftNew/attachments"): return "attachment-created"
        case ("POST", "me/messages/AADraftNew/attachments/createUploadSession"): return "upload-session"
        case ("POST", "me/messages/AADraftNew/send"), ("POST", "me/messages/AADraftNew/permanentDelete"),
            ("POST", "me/messages/AADraftOld/permanentDelete"):
            return "empty-page"
        default: return FixtureGraph.mailbox(request)
        }
    }

    private func signedIn(_ route: @escaping @Sendable (URLRequest) -> String? = Self.mailbox) async throws
        -> (OutlookClient, FixtureGraph)
    {
        let graph = FixtureGraph(route)
        return (try await OutlookClient.signedIn(to: graph), graph)
    }

    private func writes(_ graph: FixtureGraph) -> [String] {
        graph.requests.filter { $0.httpMethod != "GET" && $0.url?.host() != "login.example.com" }.map { request in
            request.url?.host() == "graph.microsoft.com" ? request.graphPath : "PUT \(request.url!.host()!)"
        }
    }

    @Test func aLargeMessageIsMadeAsADraftGivenItsFilesThenSent() async throws {
        #expect(Self.raw.count > OutlookClient.mimeLimit)
        let (outlook, graph) = try await signedIn()
        try await outlook.send(Self.raw, inThread: "c1")

        #expect(
            writes(graph) == [
                "me/messages", "me/messages/AADraftNew/attachments",
                "me/messages/AADraftNew/attachments/createUploadSession", "PUT outlook.office.com",
                "PUT outlook.office.com", "me/messages/AADraftNew/attachments", "me/messages/AADraftNew/send",
            ])
        let created = try #require(graph.requests.first { $0.httpMethod == "POST" && $0.graphPath == "me/messages" })
        let body = try #require(created.httpBody)
        let mime = MIMEPart(parsing: try #require(Data(base64Encoded: body)))
        #expect(mime.header("Message-ID") == "<id1@goodmail.app>")
        #expect(mime.content().body.plain?.hasPrefix("Here") == true)
        #expect(mime.content().attachments.isEmpty)

        let small = graph.requests.filter { $0.graphPath == "me/messages/AADraftNew/attachments" }
        let picture = try JSONSerialization.jsonObject(with: try #require(small.first?.httpBody)) as? [String: Any]
        #expect(picture?["@odata.type"] as? String == "#microsoft.graph.fileAttachment")
        #expect(picture?["name"] as? String == "logo.png")
        #expect(picture?["contentId"] as? String == "logo")
        #expect(picture?["isInline"] as? Bool == true)
        #expect(picture?["contentBytes"] as? String == Data([1, 2]).base64EncodedString())
        let notes = try JSONSerialization.jsonObject(with: try #require(small.last?.httpBody)) as? [String: Any]
        #expect(notes?["name"] as? String == "notes.txt")
        #expect(notes?["isInline"] as? Bool == false)
        #expect(notes?["contentId"] == nil)

        let session = try #require(graph.requests.first { $0.graphPath.hasSuffix("createUploadSession") })
        let item = try JSONSerialization.jsonObject(with: try #require(session.httpBody)) as? [String: [String: Any]]
        #expect(item?["AttachmentItem"]?["name"] as? String == "clip.mov")
        #expect(item?["AttachmentItem"]?["size"] as? Int == Self.large.count)
        #expect(item?["AttachmentItem"]?["attachmentType"] as? String == "file")
    }

    @Test func theFileGoesUpInPiecesWithoutTheAccountsToken() async throws {
        let (outlook, graph) = try await signedIn()
        try await outlook.send(Self.raw, inThread: nil)

        let pieces = graph.requests.filter { $0.url?.host() == "outlook.office.com" }
        let piece = GraphTransport.uploadPiece
        #expect(
            pieces.map { $0.value(forHTTPHeaderField: "Content-Range") } == [
                "bytes 0-\(piece - 1)/\(Self.large.count)",
                "bytes \(piece)-\(Self.large.count - 1)/\(Self.large.count)",
            ])
        #expect(pieces.allSatisfy { $0.httpMethod == "PUT" && $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(pieces.compactMap(\.httpBody).reduce(Data(), +) == Self.large)
        #expect(pieces.first?.url?.query()?.contains("authtoken=session-token") == true)
    }

    @Test func aLargeDraftIsSavedWithItsFilesAndReplacesTheOld() async throws {
        let (outlook, graph) = try await signedIn()
        let old = Message.ID(accountID: AccountID(rawValue: "o1"), messageID: "AADraftOld")
        let saved = try await outlook.saveDraft(Self.raw, inThread: "c1", replacing: old)
        #expect(saved?.messageID == "AADraftNew")
        #expect(writes(graph).last == "me/messages/AADraftOld/permanentDelete")
        #expect(!writes(graph).contains("me/messages/AADraftNew/send"))
    }

    @Test func aDraftWhoseFileGraphRefusesIsDeletedAndTheOldOneKept() async throws {
        let (outlook, graph) = try await signedIn { request in
            request.graphPath == "me/messages/AADraftNew/attachments" ? "status-400" : Self.mailbox(request)
        }
        let old = Message.ID(accountID: AccountID(rawValue: "o1"), messageID: "AADraftOld")
        await #expect(throws: ProviderError.rejected) {
            try await outlook.saveDraft(Self.raw, inThread: "c1", replacing: old)
        }
        #expect(writes(graph).last == "me/messages/AADraftNew/permanentDelete")
        #expect(!writes(graph).contains("me/messages/AADraftOld/permanentDelete"))
    }

    @Test func anUploadCutOffForGoodFailsTheTryButNotTheMessage() async throws {
        let (outlook, graph) = try await signedIn { request in
            request.url?.host() == "outlook.office.com" ? "status-503" : Self.mailbox(request)
        }
        await #expect(throws: UploadInterrupted.self) { try await outlook.send(Self.raw, inThread: nil) }
        #expect(writes(graph).last == "me/messages/AADraftNew/permanentDelete")
    }

    @Test func anUploadGoesOnFromWhereTheSessionSaysAfterAPieceFails() async throws {
        let failed = Flag()
        let (outlook, graph) = try await signedIn { request in
            guard request.url?.host() == "outlook.office.com" else { return Self.mailbox(request) }
            switch request.httpMethod {
            case "GET": return "upload-status"
            // The second piece fails once, after the first went.
            case _ where request.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes 0-") == false:
                return failed.setOnce() ? "status-500" : "empty-page"
            default: return "empty-page"
            }
        }
        try await outlook.send(Self.raw, inThread: nil)
        let pieces = graph.requests.filter { $0.url?.host() == "outlook.office.com" }
        #expect(pieces.map { $0.httpMethod ?? "" } == ["PUT", "PUT", "GET", "PUT"])
        #expect(pieces.compactMap(\.httpBody).dropLast().reduce(Data(), +) == Self.large)
        #expect(writes(graph).last == "me/messages/AADraftNew/send")
    }

    @Test func aRetryAfterTheMessageWentSendsNothing() async throws {
        let (outlook, graph) = try await signedIn { request in
            request.httpMethod == "GET" && request.graphPath == "me/messages"
                && request.query("$filter") == "internetMessageId eq '<id1@goodmail.app>'"
                ? "earlier-sent" : Self.mailbox(request)
        }
        try await outlook.send(Self.raw, inThread: nil)
        #expect(writes(graph).isEmpty)
    }

    @Test func aRetryDeletesTheDraftAnEarlierTryLeftThenSends() async throws {
        let (outlook, graph) = try await signedIn { request in
            if request.graphPath == "me/messages/AADraftHalf/permanentDelete" { return "empty-page" }
            return request.httpMethod == "GET" && request.graphPath == "me/messages"
                && request.query("$filter")?.hasPrefix("internetMessageId") == true
                ? "earlier-draft" : Self.mailbox(request)
        }
        try await outlook.send(Self.raw, inThread: nil)
        #expect(writes(graph).first == "me/messages/AADraftHalf/permanentDelete")
        #expect(writes(graph).last == "me/messages/AADraftNew/send")
    }

    @Test(arguments: [(400, true), (500, false)])
    func aSendGraphRefusesDeletesTheDraftButOneThatMayHaveGoneDoesNot(status: Int, deletes: Bool) async throws {
        let (outlook, graph) = try await signedIn { request in
            request.graphPath == "me/messages/AADraftNew/send" ? "status-\(status)" : Self.mailbox(request)
        }
        await #expect(throws: (any Error).self) { try await outlook.send(Self.raw, inThread: nil) }
        #expect(writes(graph).contains("me/messages/AADraftNew/permanentDelete") == deletes)
        #expect(writes(graph).filter { $0 == "me/messages/AADraftNew/send" }.count == 1, "a send is never sent twice")
    }

    @Test func anUploadThatLeadsAnywhereButHTTPSIsRefused() async throws {
        let graph = FixtureGraph(Self.mailbox)
        let outlook = try await OutlookClient.signedIn(to: graph)
        await #expect(throws: ProviderError.rejected) {
            try await outlook.graph.upload(Data([1]), to: URL(string: "http://outlook.office.com/upload")!)
        }
        #expect(graph.requests.isEmpty)
    }
}

/// Turns true the first time it is asked, for a reply that fails once.
private final class Flag: Sendable {
    private let isSet = Mutex(false)

    /// Whether this is the first time.
    func setOnce() -> Bool {
        isSet.withLock { isSet in
            defer { isSet = true }
            return !isSet
        }
    }
}

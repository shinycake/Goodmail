import Foundation
import MailCore

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// A message too large for one MIME request: made as a draft from its MIME without the files, then given each file
/// on its own, a small one in one request and a large one through an upload session in pieces, as Graph asks for
/// messages over 4 MB.
extension OutlookClient {
    /// Sends `raw` as a draft given its files. An earlier try at the same message may have left a draft, made in
    /// part or whole, or sent it with no answer heard: one sent means this one is too, and any left is deleted, so
    /// a retry neither sends twice nor leaves copies in Drafts.
    func sendInParts(_ raw: Data) async throws {
        if let messageID = MIMEPart.header("Message-ID", ofMessage: raw) {
            let earlier = try await copies(of: messageID)
            if earlier.contains(where: { !$0.isDraft }) { return }
            for copy in earlier {
                try await deleteDraft(Message.ID(accountID: graph.session.accountID, messageID: copy.id))
            }
        }
        try await sendDraft(try await createdInParts(raw))
    }

    /// The draft `raw` makes, its files added; one that fails part way is deleted again.
    func createdInParts(_ raw: Data) async throws -> String {
        let (message, files) = MIMEWriter.separatingFiles(raw)
        let reply = try await postMIME(message, to: "me/messages")
        guard let draft = try? JSONDecoder().decode(CreatedMessage.self, from: reply).id else {
            throw ProviderError.rejected
        }
        do {
            for file in files { try await attach(file, to: draft) }
        } catch {
            try? await deleteDraft(Message.ID(accountID: graph.session.accountID, messageID: draft))
            throw Self.rejectedIfRefused(error)
        }
        return draft
    }

    /// The messages in the mailbox written with `messageID`, as Exchange keeps the header (`internetMessageId`).
    private func copies(of messageID: String) async throws -> [EarlierCopy] {
        let page: GraphPage<EarlierCopy> = try await graph.get(
            "me/messages",
            query: [
                URLQueryItem(
                    name: "$filter", value: "internetMessageId eq '\(messageID.replacing("'", with: "''"))'"),
                URLQueryItem(name: "$select", value: "id,isDraft"),
            ])
        return page.value
    }

    /// Sends a draft `createdInParts` made. One Graph turns away is deleted; one whose answer was lost is left, since
    /// it may be in Sent Items now, under the same ID, for the next try to find.
    private func sendDraft(_ draft: String) async throws {
        do {
            try await graph.send(
                GraphTransport.baseURL.appending(path: "me/messages/\(draft)/send"), method: "POST", payload: nil,
                replay: .onlyIfRefused)
        } catch let error as GraphError where (400..<500).contains(error.status) {
            try? await deleteDraft(Message.ID(accountID: graph.session.accountID, messageID: draft))
            throw Self.rejectedIfRefused(error)
        }
    }

    /// Graph refuses an upload session for a file under 3 MB, and a request over 4 MB, which base64 makes a file of
    /// about 3 MB.
    static let uploadSessionThreshold = 3 * 1024 * 1024

    private func attach(_ file: SeparatedFile, to draft: String) async throws {
        let attachments = GraphTransport.baseURL.appending(path: "me/messages/\(draft)/attachments")
        guard file.data.count >= Self.uploadSessionThreshold else {
            try await graph.send(attachments, method: "POST", json: FileAttachment(file), replay: .onlyIfRefused)
            return
        }
        let reply = try await graph.send(
            attachments.appending(path: "createUploadSession"), method: "POST",
            json: ["AttachmentItem": UploadItem(file)], replay: .onlyIfRefused)
        guard let session = try? JSONDecoder().decode(UploadSession.self, from: reply),
            let url = URL(string: session.uploadUrl)
        else { throw ProviderError.rejected }
        do {
            try await graph.upload(file.data, to: url)
        } catch {
            // An upload cut off, or its session expired, says nothing against the file: the message tries again.
            throw UploadInterrupted(cause: error)
        }
    }

    /// A request Graph turned away for what it holds, which sending again won't change.
    private static func rejectedIfRefused(_ error: any Error) -> any Error {
        guard let error = error as? GraphError, error.retryable == nil, (400..<500).contains(error.status) else {
            return error
        }
        return ProviderError.rejected
    }
}

/// A file's upload that stopped part way, for a reason that may pass.
struct UploadInterrupted: Error {
    let cause: any Error
}

/// A message an earlier try made, as `copies(of:)` finds it.
private struct EarlierCopy: Decodable {
    let id: String
    let isDraft: Bool
}

extension GraphTransport {
    /// How much of a file each request of an upload session carries: under Graph's 4 MB, in the 320 KiB steps its
    /// other upload sessions ask for.
    static let uploadPiece = 10 * 320 * 1024

    /// Puts `data` to an upload session's `url`, a piece at a time. The URL carries its own token, so the account's
    /// is never sent with it, wherever it leads. A piece that fails, or whose answer is lost, is followed by asking
    /// the session where to go on from (`nextExpectedRanges`), as Graph asks, a few times before giving up.
    func upload(_ data: Data, to url: URL) async throws {
        guard url.scheme?.lowercased() == "https" else { throw ProviderError.rejected }
        var start = 0
        var failures = 0
        while start < data.count {
            let end = min(start + Self.uploadPiece, data.count)
            do {
                try await put(data.subdata(in: start..<end), at: start, of: data.count, to: url)
                start = end
            } catch {
                failures += 1
                try Task.checkCancellation()
                guard failures <= retryDelays.count else { throw error }
                try await Task.sleep(for: retryDelays[failures - 1])
                guard let next = try? await nextExpected(at: url) else { throw error }
                start = next
            }
        }
    }

    private func put(_ piece: Data, at start: Int, of total: Int, to url: URL) async throws {
        let range = "bytes \(start)-\(start + piece.count - 1)/\(total)"
        try await sendRetrying(replay: .onlyIfRefused) {
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(range, forHTTPHeaderField: "Content-Range")
            request.setValue(String(piece.count), forHTTPHeaderField: "Content-Length")
            request.httpBody = piece
            return request
        }
    }

    /// Where the session wants the next byte from: the start of the first range it still expects.
    private func nextExpected(at url: URL) async throws -> Int? {
        let reply = try await sendRetrying(replay: .safe) { URLRequest(url: url) }
        let status = try JSONDecoder().decode(UploadSession.Status.self, from: reply)
        return status.nextExpectedRanges.first.flatMap { Int($0.prefix { $0 != "-" }) }
    }
}

/// A file added to a message in one request (`fileAttachment`).
private struct FileAttachment: Encodable {
    let name: String
    let contentType: String
    let contentBytes: String
    let isInline: Bool
    let contentId: String?

    init(_ file: SeparatedFile) {
        name = file.filename
        contentType = file.mimeType
        contentBytes = file.data.base64EncodedString()
        isInline = file.isInline
        contentId = file.contentID
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("#microsoft.graph.fileAttachment", forKey: .type)
        try container.encode(name, forKey: .name)
        try container.encode(contentType, forKey: .contentType)
        try container.encode(contentBytes, forKey: .contentBytes)
        try container.encode(isInline, forKey: .isInline)
        try container.encodeIfPresent(contentId, forKey: .contentId)
    }

    private enum CodingKeys: String, CodingKey {
        case type = "@odata.type"
        case name, contentType, contentBytes, isInline, contentId
    }
}

/// The file an upload session is opened for (`attachmentItem`).
private struct UploadItem: Encodable {
    let attachmentType = "file"
    let name: String
    let size: Int
    let contentType: String
    let isInline: Bool
    let contentId: String?

    init(_ file: SeparatedFile) {
        name = file.filename
        size = file.data.count
        contentType = file.mimeType
        isInline = file.isInline
        contentId = file.contentID
    }
}

/// Where an upload session takes a file's bytes.
private struct UploadSession: Decodable {
    let uploadUrl: String

    /// What the session says it still needs, as `bytes` ranges such as `3276800-`.
    struct Status: Decodable {
        let nextExpectedRanges: [String]
    }
}

/// The part of a created message the next draft save needs.
struct CreatedMessage: Decodable {
    let id: String
}

public import Foundation
public import MailCore

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// Sending, drafts and the address book. Graph takes a whole RFC 5322 message as base64 text, so the composed MIME
/// goes out as it is, headers and all; one too large for that goes as a draft given its files one by one.
extension OutlookClient: DirectSending {
    /// The largest message Graph takes as MIME: a request is capped at 4 MB, and base64 grows the message by a third.
    /// A larger one is made in parts (`createdInParts`).
    static let mimeLimit = 3_000_000

    /// Outlook.com takes 20 MB of files in a message, which its MIME writes in about 27; Exchange Online takes more.
    public var largestMessage: Int { 25_000_000 }

    /// Graph's `sendMail` is sent over the client's own connection for now. A background upload, as Gmail does,
    /// can follow once `answer(status:body:)` and `hasSent(messageID:)` are written for Graph.
    public var sending: Sending { .direct(self) }

    /// Sends `raw`, or a draft made from it when it is too large to send as it is. Exchange files it in Sent Items,
    /// in the conversation its `In-Reply-To` and `References` headers name, so the thread needs no ID of its own here
    /// and `fileSent` has nothing to do.
    public func send(_ raw: Data, inThread threadID: String?) async throws {
        if raw.count > Self.mimeLimit {
            try await sendInParts(raw)
        } else {
            try await postMIME(raw, to: "me/sendMail")
        }
    }

    /// Saves `raw` as a new draft, then deletes the one it replaces. Graph can't rewrite a draft from MIME, and
    /// creating first means a failure never loses the user's draft.
    @discardableResult
    public func saveDraft(_ raw: Data, inThread threadID: String?, replacing: Message.ID?) async throws -> Message.ID? {
        let created: String?
        if raw.count > Self.mimeLimit {
            created = try await createdInParts(raw)
        } else {
            created = try? JSONDecoder().decode(CreatedMessage.self, from: try await postMIME(raw, to: "me/messages"))
                .id
        }
        if let replacing { try await deleteDraft(replacing) }
        return created.map { Message.ID(accountID: graph.session.accountID, messageID: $0) }
    }

    /// Deletes the draft for good, as Gmail does, rather than moving it to Deleted Items. One already gone is fine.
    public func deleteDraft(_ message: Message.ID) async throws {
        let url = GraphTransport.baseURL.appending(path: "me/messages/\(message.messageID)/permanentDelete")
        do {
            try await graph.send(url, method: "POST", payload: nil)
        } catch let error as GraphError where error.status == 404 {
            return
        }
    }

    /// The saved contacts, then the people the account writes to most, each address once.
    public func contacts() async throws -> [Contact] {
        var saved: [GraphContact] = []
        var next: URL? = GraphTransport.baseURL.appending(path: "me/contacts").appending(queryItems: [
            URLQueryItem(name: "$select", value: "displayName,emailAddresses"),
            URLQueryItem(name: "$top", value: "1000"),
        ])
        while let url = next {
            let page: GraphPage<GraphContact> = try await graph.get(url)
            saved += page.value
            next = page.nextLink
        }
        // People ranks by how much the account writes to them; its first page is the part worth suggesting.
        let people: GraphPage<GraphPerson> = try await graph.get(
            "me/people",
            query: [
                URLQueryItem(name: "$select", value: "displayName,scoredEmailAddresses"),
                URLQueryItem(name: "$top", value: "1000"),
            ])
        var seen: Set<String> = []
        return (saved.flatMap(\.contacts) + people.value.flatMap(\.contacts)).filter {
            seen.insert($0.address.lowercased()).inserted
        }
    }

    /// Graph's reply: the created message for a draft, nothing for a send.
    @discardableResult
    func postMIME(_ raw: Data, to path: String) async throws -> Data {
        guard raw.count <= Self.mimeLimit else { throw ProviderError.rejected }
        do {
            return try await graph.send(
                GraphTransport.baseURL.appending(path: path), method: "POST",
                payload: (raw.base64EncodedData(), "text/plain"), replay: .onlyIfRefused)
        } catch let error as GraphError where error.status == 400 {
            throw ProviderError.rejected
        }
    }
}

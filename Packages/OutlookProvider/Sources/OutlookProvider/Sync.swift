public import Foundation
public import MailCore

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// Incremental sync. Every message Exchange changes, by a move, a flag or arriving, gets a new
/// `lastModifiedDateTime`, so the conversations of the messages modified since the cursor are the ones to refetch.
/// A message deleted for good leaves nothing to find that way, and mail is deleted for good almost always from
/// Deleted Items, so that folder's delta query reports those and the message index names their conversations.
extension OutlookClient {
    public func currentCursor() async throws -> String {
        let latest: GraphPage<ModifiedMessage> = try await graph.get(
            "me/messages",
            query: [
                URLQueryItem(name: "$select", value: ModifiedMessage.fields),
                URLQueryItem(name: "$orderby", value: "lastModifiedDateTime desc"),
                URLQueryItem(name: "$top", value: "1"),
            ])
        var deletedItems: URL?
        if let folder = try await folderDirectory().wellKnown[.deleteditems] {
            deletedItems = try await deltaLink(endingRoundFrom: Self.deltaStart(in: folder))
        }
        let newest = latest.value.first
        return OutlookCursor(
            modifiedSince: newest?.lastModifiedDateTime ?? Self.earliest,
            readAtModifiedSince: Set(newest.map { [$0.id] } ?? []), deletedItems: deletedItems
        ).rawValue
    }

    /// Throws `ProviderError.cursorExpired` for a cursor this client didn't write, and when Graph no longer keeps
    /// the Deleted Items delta it names.
    ///
    /// The index says which conversation a deleted message was in, and nothing else does, so this never takes an
    /// entry out of it. The sync asks again from the same cursor when anything after failed, here or in fetching
    /// and storing the conversations, and finds the same deleted messages' conversations. A deleted message's entry
    /// goes when its conversation is fetched and found without it (`threads(withIDs:)`).
    public func changes(since cursor: String) async throws -> ChangeSet {
        let old = try OutlookCursor(cursor)
        let accountID = graph.session.accountID
        let delta: DeltaRound? = if let link = old.deletedItems { try await readDelta(from: link) } else { nil }
        let modified = try await messages(changedSince: old)

        let gone = delta?.removed.map(\.id) ?? []
        var threadIDs = Set(try index.indexEntries(withKeys: gone, account: accountID).map(\.threadID))
        threadIDs.formUnion((delta?.changed ?? []).compactMap(\.conversationId))
        threadIDs.formUnion(modified.compactMap(\.conversationId))
        try index.record(
            modified.compactMap { message in
                message.conversationId.map { MessageIndexEntry(key: message.id, threadID: $0) }
            }, account: accountID)
        return ChangeSet(
            threadIDs: threadIDs, cursor: old.advanced(past: modified, deletedItems: delta?.next).rawValue)
    }

    /// Every message changed since `cursor`, oldest change first. Several messages can share a timestamp, so one
    /// changed at the cursor's own time is new unless the cursor already read it.
    private func messages(changedSince cursor: OutlookCursor) async throws -> [ModifiedMessage] {
        // The literal drops fractions of a second, so the query also returns messages from just before the cursor;
        // they are left out here.
        var next: URL? = GraphTransport.baseURL.appending(path: "me/messages").appending(queryItems: [
            URLQueryItem(name: "$filter", value: "lastModifiedDateTime ge \(Self.literal(cursor.modifiedSince))"),
            URLQueryItem(name: "$orderby", value: "lastModifiedDateTime"),
            URLQueryItem(name: "$select", value: ModifiedMessage.fields),
            URLQueryItem(name: "$top", value: "1000"),
        ])
        var messages: [ModifiedMessage] = []
        while let url = next {
            let page: GraphPage<ModifiedMessage> = try await graph.get(url)
            messages += page.value.filter(cursor.isNew)
            next = page.nextLink
        }
        return messages
    }

    /// Every page of a round of a delta query from `url`: what changed, what went, and the link for next time.
    private func readDelta(from url: URL) async throws -> DeltaRound {
        var changed: [DeltaMessage] = []
        var removed: [DeltaMessage] = []
        var url = url
        while true {
            let page: GraphDeltaPage<DeltaMessage> = try await deltaPage(url)
            for message in page.value {
                if message.removed == nil { changed.append(message) } else { removed.append(message) }
            }
            switch page.link {
            case .next(let next): url = next
            case .delta(let delta): return DeltaRound(changed: changed, removed: removed, next: delta)
            }
        }
    }

    /// The delta link a round from `url` ends with, for a new cursor. Graph gives the link only once the round has
    /// listed everything in the folder: asking for the latest link outright is documented for directory and file
    /// resources, not for mail. So the round is walked in pages as large as Graph will give, and nothing of a page
    /// is read but its link.
    ///
    /// Only this walk asks for a page size. A round that `readDelta` reads names messages by ID, which have to be
    /// the immutable IDs the index holds, so that request's one preference is left as it has always been sent.
    private func deltaLink(endingRoundFrom url: URL) async throws -> URL {
        var url = url
        while true {
            let link: GraphDeltaLink = try await deltaPage(url, pageSize: Self.walkPageSize)
            switch link {
            case .next(let next): url = next
            case .delta(let delta): return delta
            }
        }
    }

    /// The most messages this client asks Graph for in a page anywhere. It is a preference: Graph gives fewer when
    /// its own limit is lower.
    private static let walkPageSize = 1000

    private func deltaPage<Page: Decodable>(_ url: URL, pageSize: Int? = nil) async throws -> Page {
        do {
            return try await graph.get(url, pageSize: pageSize)
        } catch let error as GraphError where error.status == 410 {
            // Graph forgot this delta's state; only a full sync catches up.
            throw ProviderError.cursorExpired
        }
    }

    private static func deltaStart(in folderID: String) -> URL {
        GraphTransport.baseURL.appending(path: "me/mailFolders/\(folderID)/messages/delta").appending(queryItems: [
            URLQueryItem(name: "$select", value: "id,conversationId")
        ])
    }
}

/// One delta query read to its end: what changed, what went, and the link for next time.
struct DeltaRound {
    let changed: [DeltaMessage]
    let removed: [DeltaMessage]
    let next: URL
}

/// Where `changes(since:)` picks up.
struct OutlookCursor: Codable, Equatable {
    /// The newest `lastModifiedDateTime` already read, by Exchange's clock.
    var modifiedSince: Date
    /// The messages already read whose change is at `modifiedSince`, so another change at that same time still
    /// counts.
    var readAtModifiedSince: Set<String>
    /// The Deleted Items delta link, or `nil` for a mailbox without that folder.
    var deletedItems: URL?

    init(modifiedSince: Date, readAtModifiedSince: Set<String>, deletedItems: URL?) {
        self.modifiedSince = modifiedSince
        self.readAtModifiedSince = readAtModifiedSince
        self.deletedItems = deletedItems
    }

    /// Throws `ProviderError.cursorExpired` for a cursor this client didn't write.
    init(_ rawValue: String) throws {
        guard let cursor = try? JSONDecoder().decode(Self.self, from: Data(rawValue.utf8)) else {
            throw ProviderError.cursorExpired
        }
        self = cursor
    }

    var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        } catch {
            preconditionFailure("A date, message IDs and a URL always encode as JSON: \(error)")
        }
    }

    /// Whether `message` changed after this cursor.
    func isNew(_ message: ModifiedMessage) -> Bool {
        message.lastModifiedDateTime > modifiedSince
            || (message.lastModifiedDateTime == modifiedSince && !readAtModifiedSince.contains(message.id))
    }

    /// The cursor once `modified` has been read.
    func advanced(past modified: [ModifiedMessage], deletedItems: URL?) -> OutlookCursor {
        guard let newest = modified.map(\.lastModifiedDateTime).max() else {
            return OutlookCursor(
                modifiedSince: modifiedSince, readAtModifiedSince: readAtModifiedSince, deletedItems: deletedItems)
        }
        let atNewest = Set(modified.filter { $0.lastModifiedDateTime == newest }.map(\.id))
        return OutlookCursor(
            modifiedSince: newest,
            readAtModifiedSince: newest == modifiedSince ? readAtModifiedSince.union(atNewest) : atNewest,
            deletedItems: deletedItems)
    }
}

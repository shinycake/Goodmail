import Foundation
public import MailCore

extension IMAPClient {
    /// Applies `action` to every copy of the thread's messages, in three passes. The folders the index lists the
    /// thread in are read (`copies(listedAt:in:on:)`). What the action does in each is settled, and the folders it
    /// files mail in are made where the account lacks them (`FolderSteps`). Only then does anything change, folder
    /// by folder. So an action the server can't take is rejected before it has changed anything, and nothing is
    /// removed on the index's word that a folder holds a copy.
    ///
    /// Moved and copied messages get new UIDs, which the index learns from the server's COPYUID; a server that
    /// doesn't say leaves them to the next `changes(since:)`.
    ///
    /// The entries of the messages this removes or moves away stay in the index for a server that will name their
    /// UIDs as gone, and are forgotten for one that won't (`settleEntries(ofRemoved:on:)`).
    ///
    /// Throws `ProviderError.rejected` when the mail can't go where the action puts it (`makeFolder(filing:in:on:)`),
    /// for a Delete Forever that finds no copy in Trash, and when a folder was remade while the action ran. Either
    /// way the device shows a change the server doesn't have, and no sync reports a thread that didn't change, so the
    /// outbox has to hear of it to put the thread back.
    ///
    /// Run again after the connection dropped (`IMAPSession.run`), an action finds the messages it had already moved
    /// or removed gone, and leaves them. A Delete Forever whose answer was lost then finds nothing in Trash and
    /// throws `rejected`, though the server did what was asked. That costs a fetch: the outbox drops a rejected
    /// action and fetches the thread, which comes back as the server has it, without the deleted messages.
    public func perform(_ action: ThreadAction, onThread threadID: String) async throws {
        try await session.run { connection in
            var folders = Folders(try await connection.mailboxes())
            let keys = try index.indexEntries(inThreads: [threadID], account: accountID).compactMap {
                MessageKey(rawValue: $0.key)
            }
            guard !keys.isEmpty else { throw ProviderError.notFound }
            let copies = try await copies(listedAt: keys, in: folders, on: connection)
            for label in FolderSteps.destinations(of: action, for: copies) {
                try await makeFolder(filing: label, in: &folders, on: connection)
            }
            for steps in try FolderSteps.steps(of: action, for: copies, filedIn: folders) where !steps.isEmpty {
                try await apply(steps, toThread: threadID, on: connection)
            }
        }
    }

    /// The third pass of `perform`: makes one folder's changes.
    private func apply(_ steps: FolderSteps, toThread threadID: String, on connection: IMAPConnection) async throws {
        // The UIDs are the folder's as it was read. Remade since, it gives them to other messages.
        guard try await connection.selection(of: steps.folder).uidValidity == steps.uidValidity else {
            throw ProviderError.rejected
        }
        for change in steps.flagChanges {
            try await connection.store([change.flag], add: change.add, on: change.uids)
        }
        for copy in steps.copies {
            let copied = try await connection.transfer(copy.headers.map(\.uid), to: copy.target, move: false)
            try record(copied, of: copy.headers, in: copy.target, threadID: threadID)
        }
        try await connection.expunge(steps.removed)
        for move in steps.moves {
            let moved = try await connection.transfer(move.headers.map(\.uid), to: move.target, move: true)
            try record(moved, of: move.headers, in: move.target, threadID: threadID)
        }
        let gone = steps.removed + steps.moves.flatMap { $0.headers.map(\.uid) }
        try await settleEntries(
            ofRemoved: gone.map { MessageKey(folder: steps.folder, uidValidity: steps.uidValidity, uid: $0) },
            on: connection)
    }

    /// Sees that the account has the folder an action files `label`'s messages in, Archive for none. An account
    /// without an Archive, Trash or Junk folder gets one made, and `folders` then lists it. Throws
    /// `ProviderError.rejected` when the server won't make it, and for any other label without a folder, as a user's
    /// folder deleted since.
    ///
    /// The account is subscribed to a folder made here. Roundcube and other webmail, common on the servers that
    /// lack these folders, list only subscribed folders, so the mail filed in one that isn't would be out of sight
    /// there. The folder holds the mail either way, so a server that refuses the subscription changes nothing.
    private func makeFolder(
        filing label: String?, in folders: inout Folders, on connection: IMAPConnection
    ) async throws {
        guard folders.folder(for: label) == nil else { return }
        for wireName in folders.newFolderNames(for: label) {
            do {
                try await connection.create(wireName)
            } catch IMAPError.refused, IMAPError.invalid {
                continue
            }
            do {
                try await connection.subscribe(to: wireName)
            } catch IMAPError.refused, IMAPError.invalid {
                // Unsubscribed, the folder still takes the mail.
            }
            // Listed again rather than assumed, so the folder is used only once the server shows it with its role.
            folders = Folders(try await connection.mailboxes())
            guard folders.folder(for: label) != nil else { break }
            return
        }
        throw ProviderError.rejected
    }

    /// Indexes the messages a COPY or MOVE put in `folder`, in the thread they came from.
    private func record(_ copy: IMAPCopy?, of headers: [IMAPMessageHeader], in folder: String, threadID: String) throws
    {
        guard let copy else { return }
        let entries = headers.compactMap { header in
            copy.uids[header.uid].map { uid in
                MessageIndexEntry(
                    key: MessageKey(folder: folder, uidValidity: copy.uidValidity, uid: uid).rawValue,
                    threadID: threadID, internetMessageID: header.messageID)
            }
        }
        try index.record(entries, account: accountID)
    }
}

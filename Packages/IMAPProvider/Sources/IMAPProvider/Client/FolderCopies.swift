import Foundation
import MailCore

/// The messages of a thread that one folder holds, as the server showed them when an action began.
///
/// The index lists where a thread's messages were when it was last fetched, and another client may have removed some
/// since. An action goes by these instead, so it never counts on a copy that is gone: removing the source of a move
/// because the target "already has" the message would then destroy the message.
struct FolderCopies: Sendable {
    /// The folder's wire name.
    var folder: String
    /// The UIDVALIDITY the headers' UIDs are of.
    var uidValidity: UInt32
    /// The label the folder gives its messages, none for Archive.
    var label: String?
    var headers: [IMAPMessageHeader]
}

extension IMAPClient {
    /// The first pass of `perform`: every folder the index lists one of the thread's messages in, read once, in the
    /// order of their names. A message the index lists that the folder no longer has, or had under another
    /// UIDVALIDITY, isn't among them.
    func copies(
        listedAt keys: [MessageKey], in folders: Folders, on connection: IMAPConnection
    ) async throws -> [FolderCopies] {
        var copies: [FolderCopies] = []
        // Read last to first, which leaves the first folder selected: the action's changes start there.
        for (folder, keys) in Dictionary(grouping: keys, by: \.folder).sorted(by: { $0.key > $1.key })
        where folders.contains(folder) {
            let selection = try await connection.select(folder)
            let uids = keys.filter { $0.uidValidity == selection.uidValidity }.map(\.uid)
            copies.append(
                FolderCopies(
                    folder: folder, uidValidity: selection.uidValidity, label: folders.label(ofFolderNamed: folder),
                    headers: try await connection.headers(of: uids)))
        }
        return copies.reversed()
    }
}

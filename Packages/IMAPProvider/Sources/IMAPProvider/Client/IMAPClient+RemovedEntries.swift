import Foundation
import MailCore

extension IMAPClient {
    /// Settles the index entries of messages this client has just expunged from a folder or moved out of it. The
    /// rule, for actions and for a deleted draft alike:
    ///
    /// - On a connection with QRESYNC the entries stay. The next `changes(since:)` hears from the server which UIDs
    ///   are gone, and an entry is all that says which thread a UID was in. Delete Forever takes the whole thread
    ///   off the device, so what is left of it in other folders comes back only if that sync can name the thread; a
    ///   moved message that the server gives no COPYUID for, and that has no Message-ID, starts a new thread where
    ///   it lands, and the thread it left is named the same way. The entry goes when the thread is fetched and
    ///   found without the message (`threads(_:known:in:on:)`).
    /// - Without QRESYNC they are forgotten here. No server then names an expunged UID: the folder's count falls,
    ///   the cursor expires, and the resync that follows fetches the threads the server still lists. Nothing would
    ///   read a kept entry, and that of a thread that is gone altogether, as after emptying Trash, would stay for
    ///   good.
    func settleEntries(ofRemoved keys: [MessageKey], on connection: IMAPConnection) async throws {
        guard await !connection.namesExpungedUIDs else { return }
        try index.forgetIndexEntries(withKeys: keys.map(\.rawValue), account: accountID)
    }
}

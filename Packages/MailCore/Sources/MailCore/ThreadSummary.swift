public import Foundation

/// A conversation as the mailbox list shows it: who wrote last, about what, and when.
public struct ThreadSummary: Identifiable, Equatable, Sendable {
    public struct ID: Hashable, Codable, Sendable {
        public let accountID: AccountID
        /// The provider's thread identifier, unique only within its account.
        public let threadID: String

        public init(accountID: AccountID, threadID: String) {
            self.accountID = accountID
            self.threadID = threadID
        }
    }

    public let id: ID
    public var subject: String
    public var snippet: String
    /// The latest message's sender.
    public var sender: Contact
    /// The latest message's date.
    public var date: Date
    public var isUnread: Bool
    public var messageCount: Int
    /// Provider label or folder identifiers, such as Gmail's `INBOX` or `CATEGORY_SOCIAL`.
    public var labelIDs: Set<String>
    /// A plain line on what the latest message is about, for a long newsletter or conversation, which the list shows
    /// in place of the snippet (`Gist`). `nil` for most mail.
    public var gist: String?

    public init(
        id: ID,
        subject: String,
        snippet: String,
        sender: Contact,
        date: Date,
        isUnread: Bool,
        messageCount: Int,
        labelIDs: Set<String>,
        gist: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.snippet = snippet
        self.sender = sender
        self.date = date
        self.isUnread = isUnread
        self.messageCount = messageCount
        self.labelIDs = labelIDs
        self.gist = gist
    }
}

public struct Contact: Equatable, Hashable, Codable, Sendable {
    public var name: String?
    public var address: String

    public init(name: String?, address: String) {
        self.name = name
        self.address = address
    }

    /// The name when there is one, otherwise the address.
    public var displayName: String {
        guard let name, !name.isEmpty else { return address }
        return name
    }
}

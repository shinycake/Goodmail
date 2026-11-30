public import Foundation

extension Message {
    /// A message read from its MIME tree: its people, subject and threading headers from the top-level headers,
    /// how to leave its mailing list (`Unsubscribe.of`), and its body and attachments as `MIMEPart.content()` picks
    /// them. What a provider keeps outside the message, its date, snippet and labels, comes in alongside.
    public init(id: ID, threadID: String, mime: MIMEPart, date: Date, snippet: String, labelIDs: Set<String>) {
        let content = mime.content()
        func header(_ name: String) -> String { mime.header(name) ?? "" }
        let from = Contact(parsing: header("From"))
        let references = Self.references(references: header("References"), inReplyTo: header("In-Reply-To"))
        self.init(
            id: id,
            threadID: threadID,
            from: from,
            to: Contact.list(parsing: header("To")),
            cc: Contact.list(parsing: header("Cc")),
            // A service's copy of a sent message may keep its Bcc header too, but only a draft is shown it again.
            bcc: labelIDs.contains(SystemLabel.draft) ? Contact.list(parsing: header("Bcc")) : [],
            replyTo: Contact.list(parsing: header("Reply-To")),
            subject: header("Subject"),
            date: date,
            snippet: snippet,
            labelIDs: labelIDs,
            body: content.body,
            attachments: content.attachments,
            internetMessageID: Self.messageIDs(in: header("Message-ID")).first,
            references: references,
            unsubscribe: Unsubscribe.of(
                mime, html: content.body.html, sender: from.address, startsThread: references.isEmpty)
        )
    }

    /// The messages this one follows, oldest first. A reply from a client that writes no `References` still names
    /// the message it answers in `In-Reply-To` (RFC 5322 §3.6.4), which is then all of its thread there is to know.
    static func references(references: String, inReplyTo: String) -> [String] {
        let listed = messageIDs(in: references)
        return listed.isEmpty ? messageIDs(in: inReplyTo) : listed
    }

    /// Every `<...>` in a header, without its brackets, so folding, missing spaces and stray comments don't matter.
    public static func messageIDs(in header: String) -> [String] {
        header.matches(of: /<([^<>\s]+)>/).map { String($0.output.1) }
    }
}

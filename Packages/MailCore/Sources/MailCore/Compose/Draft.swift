public import Foundation

/// A message being written: who it goes to, what it says, and the conversation it answers.
public struct Draft: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var accountID: AccountID
    public var to: [Contact]
    public var cc: [Contact]
    public var bcc: [Contact]
    public var subject: String
    /// What the writer typed, as HTML and as plain text.
    public var body: MessageBody
    /// The quoted conversation sent below the body, as HTML and as plain text. Kept apart so the editor shows only
    /// what is being written.
    public var quote: MessageBody?
    /// The provider's thread this message joins, for replies and forwards.
    public var threadID: String?
    /// `In-Reply-To` and `References`, so every mail client threads the reply.
    public var inReplyTo: String?
    public var references: [String]
    /// Files sent with the message, in the order they were added.
    public var attachments: [DraftAttachment]
    /// The pictures the quoted conversation shows in place, each with the `Content-ID` the quote's HTML names it
    /// by. They go with the message, inside it rather than listed with its files, so the quote shows them to whoever
    /// receives it. One the quote no longer shows is left out.
    public var inlineImages: [DraftAttachment]
    /// The provider's saved copy of this draft, replaced when it is saved again and removed once it is sent.
    public var savedDraft: Message.ID?
    /// One of the account's other addresses to send as, such as a Gmail send-as alias. `nil` sends from the
    /// account's own address.
    public var alias: Contact?

    public init(
        id: UUID = UUID(),
        accountID: AccountID,
        to: [Contact] = [],
        cc: [Contact] = [],
        bcc: [Contact] = [],
        subject: String = "",
        body: MessageBody = MessageBody(html: "", plain: ""),
        quote: MessageBody? = nil,
        threadID: String? = nil,
        inReplyTo: String? = nil,
        references: [String] = [],
        attachments: [DraftAttachment] = [],
        inlineImages: [DraftAttachment] = [],
        savedDraft: Message.ID? = nil,
        alias: Contact? = nil
    ) {
        self.id = id
        self.accountID = accountID
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.quote = quote
        self.threadID = threadID
        self.inReplyTo = inReplyTo
        self.references = references
        self.attachments = attachments
        self.inlineImages = inlineImages
        self.savedDraft = savedDraft
        self.alias = alias
    }

    private enum CodingKeys: String, CodingKey {
        case id, accountID, to, cc, bcc, subject, body, quote, threadID, inReplyTo, references, attachments,
            inlineImages, savedDraft, alias
    }

    /// Drafts saved before attachments or quoted pictures existed decode with none, and those saved before aliases
    /// with no alias.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            accountID: try container.decode(AccountID.self, forKey: .accountID),
            to: try container.decode([Contact].self, forKey: .to),
            cc: try container.decode([Contact].self, forKey: .cc),
            bcc: try container.decode([Contact].self, forKey: .bcc),
            subject: try container.decode(String.self, forKey: .subject),
            body: try container.decode(MessageBody.self, forKey: .body),
            quote: try container.decodeIfPresent(MessageBody.self, forKey: .quote),
            threadID: try container.decodeIfPresent(String.self, forKey: .threadID),
            inReplyTo: try container.decodeIfPresent(String.self, forKey: .inReplyTo),
            references: try container.decode([String].self, forKey: .references),
            attachments: try container.decodeIfPresent([DraftAttachment].self, forKey: .attachments) ?? [],
            inlineImages: try container.decodeIfPresent([DraftAttachment].self, forKey: .inlineImages) ?? [],
            savedDraft: try container.decodeIfPresent(Message.ID.self, forKey: .savedDraft),
            alias: try container.decodeIfPresent(Contact.self, forKey: .alias)
        )
    }

    public var recipients: [Contact] { to + cc + bcc }

    /// Who the message goes out as: the account, or its alias under the account's name when the alias has none.
    public func sender(account: Contact) -> Contact {
        guard let alias else { return account }
        return alias.name?.isEmpty == false ? alias : Contact(name: account.name, address: alias.address)
    }

    /// The alias a message about `message` goes from, as Gmail picks it: the one the account sent it from, else the
    /// first it was sent to. `nil` when it involves none, so the account's own address answers.
    static func alias(for message: Message, among aliases: [Contact]) -> Contact? {
        ([message.from] + message.to + message.cc).lazy.compactMap { alias(matching: $0, among: aliases) }.first
    }

    private static func alias(matching contact: Contact, among aliases: [Contact]) -> Contact? {
        aliases.first { $0.address.caseInsensitiveCompare(contact.address) == .orderedSame }
    }

    /// A reply to `message`, from the account at `accountEmail`, or from the one of its `aliases` the message was
    /// sent to. Reply all adds everyone else on it, except the account and its aliases. `id` names a draft that
    /// already exists, as a chat's reply stays one draft through every version kept of it.
    public static func reply(
        to message: Message, all: Bool, accountEmail: String, aliases: [Contact] = [],
        wording: QuoteWording = .english, timeZone: TimeZone = .current, id: ID = ID()
    ) -> Draft {
        let mine = [Contact(name: nil, address: accountEmail)] + aliases
        let isMine = { (contact: Contact) in contains(mine, contact) }
        // Replying to your own message goes back to the people you wrote to.
        let primary = isMine(message.from) ? message.to : (message.replyTo.isEmpty ? [message.from] : message.replyTo)
        var to = unique(primary)
        var cc: [Contact] = []
        if all {
            cc = unique((message.to + message.cc).filter { !isMine($0) && !contains(to, $0) })
            if !isMine(message.from) { to = to.filter { !isMine($0) } }
        }
        return Draft(
            id: id,
            accountID: message.id.accountID,
            to: to,
            cc: cc,
            subject: prefixed(message.subject, with: "Re:", recognizing: ["re:"]),
            quote: quote(of: message, wording: wording, timeZone: timeZone),
            threadID: message.threadID,
            inReplyTo: message.internetMessageID,
            references: message.references + (message.internetMessageID.map { [$0] } ?? []),
            inlineImages: shownImages(of: message),
            alias: alias(for: message, among: aliases)
        )
    }

    /// A forward of `message` to people yet to be chosen, in the same thread, with the files it carries, from the
    /// one of the account's `aliases` it was sent to, if any.
    public static func forward(
        _ message: Message, aliases: [Contact] = [], wording: QuoteWording = .english, timeZone: TimeZone = .current
    ) -> Draft {
        Draft(
            accountID: message.id.accountID,
            subject: prefixed(message.subject, with: "Fwd:", recognizing: ["fwd:", "fw:"]),
            quote: forwardedQuote(of: message, wording: wording, timeZone: timeZone),
            threadID: message.threadID,
            references: message.references + (message.internetMessageID.map { [$0] } ?? []),
            attachments: forwardedFiles(of: message),
            inlineImages: shownImages(of: message),
            alias: alias(for: message, among: aliases)
        )
    }

    /// A forward of `message` to people yet to be chosen, carrying the whole original as a `message/rfc822` file
    /// rather than quoting it, so its headers, body and files reach the recipient exactly as they came.
    /// It goes from the one of the account's `aliases` the original was sent to, if any.
    public static func forwardAsAttachment(
        _ message: Message, aliases: [Contact] = [], wording: QuoteWording = .english
    ) -> Draft {
        Draft(
            accountID: message.id.accountID,
            subject: prefixed(message.subject, with: "Fwd:", recognizing: ["fwd:", "fw:"]),
            threadID: message.threadID,
            references: message.references + (message.internetMessageID.map { [$0] } ?? []),
            attachments: [
                DraftAttachment(
                    filename: emlName(message.subject, untitled: wording.untitledMessage), mimeType: "message/rfc822",
                    content: .message(message.id, size: estimatedSize(of: message)))
            ],
            alias: alias(for: message, among: aliases)
        )
    }

    /// A new message written from a copy of `message`: its recipients, subject, body and files, outside its thread,
    /// so a message already sent can go again, changed or to someone else, from the alias it went from.
    public static func editAsNew(_ message: Message, aliases: [Contact] = []) -> Draft {
        let (body, quote) = written(in: message)
        return Draft(
            accountID: message.id.accountID,
            to: message.to,
            cc: message.cc,
            bcc: message.bcc,
            subject: message.subject,
            body: body,
            quote: quote,
            attachments: forwardedFiles(of: message),
            inlineImages: shownImages(of: message),
            alias: alias(matching: message.from, among: aliases)
        )
    }

    /// A draft saved with the provider, reopened to edit and send, from the alias it was saved from. Its files stay
    /// with the provider until it goes.
    public static func editing(_ message: Message, aliases: [Contact] = []) -> Draft {
        let (body, quote) = written(in: message)
        return Draft(
            accountID: message.id.accountID,
            to: message.to,
            cc: message.cc,
            bcc: message.bcc,
            subject: message.subject,
            body: body,
            quote: quote,
            threadID: message.threadID,
            inReplyTo: message.references.last,
            references: message.references,
            attachments: forwardedFiles(of: message),
            inlineImages: shownImages(of: message),
            savedDraft: message.id,
            alias: alias(matching: message.from, among: aliases)
        )
    }

    /// The files a reader lists for `message`, to send on without downloading them first.
    private static func forwardedFiles(of message: Message) -> [DraftAttachment] {
        message.attachments.filter { !$0.isInline }.map {
            DraftAttachment(filename: $0.filename, mimeType: $0.mimeType, content: .forwarded($0, in: message.id))
        }
    }

    /// The pictures `message` shows in its body, to send on inside a message that quotes or copies that body.
    private static func shownImages(of message: Message) -> [DraftAttachment] {
        message.attachments.filter(\.isInline).map {
            DraftAttachment(
                filename: $0.filename, mimeType: $0.mimeType, content: .forwarded($0, in: message.id),
                contentID: $0.contentID)
        }
    }

    /// What `message` says, as a draft holds it: what its writer wrote, to edit, and the conversation it quotes
    /// below that, kept as it is. The plain text of each is read from its HTML, since the message's own plain part
    /// runs the two together, and an HTML-only message has none. The quote's keeps the `>` before each quoted
    /// line, which is how a reader of the plain text tells the answer from what it answers.
    private static func written(in message: Message) -> (body: MessageBody, quote: MessageBody?) {
        guard let html = message.body.markup else { return (message.body, nil) }
        let (written, quote) = QuotedHTML.split(html)
        let quoted = quote.map { quote in
            MessageBody(
                html: quote,
                plain: ReplyText.markingQuotes(inHTML: quote).plain.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (MessageBody(html: written, plain: HTMLEntities.plainText(fromHTML: written)), quoted)
    }

    /// The subject as a file name, without the characters file systems refuse.
    static func emlName(_ subject: String, untitled: String) -> String {
        let refused = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let kept = subject.unicodeScalars.filter { !refused.contains($0) && !$0.isControl }
        let name = String(String.UnicodeScalarView(kept))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(name.isEmpty ? untitled : String(name.prefix(100))).eml"
    }

    /// About how big the original is, for the composer's size limit, before its bytes are fetched.
    private static func estimatedSize(of message: Message) -> Int {
        (message.body.html?.utf8.count ?? 0) + (message.body.plain?.utf8.count ?? 0)
            + message.attachments.reduce(0) { $0 + $1.size * 4 / 3 }
    }

    private static func prefixed(_ subject: String, with prefix: String, recognizing known: [String]) -> String {
        let lower = subject.lowercased()
        if known.contains(where: lower.hasPrefix) { return subject }
        return subject.isEmpty ? prefix : "\(prefix) \(subject)"
    }

    private static func contains(_ list: [Contact], _ contact: Contact) -> Bool {
        list.contains { $0.address.caseInsensitiveCompare(contact.address) == .orderedSame }
    }

    private static func unique(_ contacts: [Contact]) -> [Contact] {
        contacts.reduce(into: []) { result, contact in
            if !contains(result, contact) { result.append(contact) }
        }
    }

    private static func dateText(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// "On Oct 12, 2026 at 9:10 AM, Dana Levi <dana@example.com> wrote:" above the original, as Gmail quotes.
    static func quote(of message: Message, wording: QuoteWording, timeZone: TimeZone) -> MessageBody {
        let attribution = wording.attribution(
            wording.isolated(dateText(message.date, locale: wording.locale, timeZone: timeZone)),
            wording.isolated(mailbox(message.from)))
        let original = originalHTML(message, keepingStyleSheets: false)
        let html = """
            <div class="gmail_quote"><div dir="\(wording.direction)" class="gmail_attr">\(HTMLText.escape(attribution))<br></div>\
            <blockquote class="gmail_quote" type="cite" style="margin:0 0 0 .8ex;border-left:1px solid #ccc;\
            padding-left:1ex">\(original)</blockquote></div>
            """
        let plain =
            attribution + "\n"
            + message.body.text.textLines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
        return MessageBody(html: html, plain: plain)
    }

    static func forwardedQuote(of message: Message, wording: QuoteWording, timeZone: TimeZone) -> MessageBody {
        let field = { (name: String, value: String) in "\(name) \(wording.isolated(value))" }
        var lines = [
            wording.forwardedMessage,
            field(wording.from, mailbox(message.from)),
            field(wording.date, dateText(message.date, locale: wording.locale, timeZone: timeZone)),
            field(wording.subject, message.subject),
        ]
        if !message.to.isEmpty { lines.append(field(wording.to, message.to.map(mailbox).joined(separator: ", "))) }
        if !message.cc.isEmpty { lines.append(field(wording.cc, message.cc.map(mailbox).joined(separator: ", "))) }
        let header = lines.map(HTMLText.escape).joined(separator: "<br>")
        let html = """
            <div class="gmail_quote"><div dir="\(wording.direction)" class="gmail_attr">\(header)<br></div><br>\
            \(originalHTML(message, keepingStyleSheets: true))</div>
            """
        return MessageBody(html: html, plain: lines.joined(separator: "\n") + "\n\n" + message.body.text)
    }

    private static func mailbox(_ contact: Contact) -> String {
        guard let name = contact.name, !name.isEmpty else { return contact.address }
        return "\(name) <\(contact.address)>"
    }

    /// The original's HTML body, or its plain text as HTML, one block per line.
    private static func originalHTML(_ message: Message, keepingStyleSheets: Bool) -> String {
        if let html = message.body.markup {
            return QuotedHTML.content(of: html, keepingStyleSheets: keepingStyleSheets)
        }
        return (message.body.plain ?? "").textLines
            .map { $0.isEmpty ? "<br>" : "<div dir=\"auto\">\(HTMLText.escape(String($0)))</div>" }.joined()
    }
}

/// A file added to a message being written.
public struct DraftAttachment: Identifiable, Hashable, Codable, Sendable {
    public enum Content: Hashable, Codable, Sendable {
        case data(Data)
        /// A file on a message the provider holds, such as one being forwarded. Fetched when the message goes.
        case forwarded(Attachment, in: Message.ID)
        /// A whole message the provider holds, sent as `message/rfc822`, of about `size` bytes. Fetched when the
        /// message goes.
        case message(Message.ID, size: Int)
    }

    public let id: UUID
    public var filename: String
    public var mimeType: String
    public var content: Content
    /// The `Content-ID`, without angle brackets, that the message's HTML shows this picture by in a `cid:` URL.
    /// `nil` for a file that is listed with the message rather than shown in it.
    public var contentID: String?

    public init(id: UUID = UUID(), filename: String, mimeType: String, content: Content, contentID: String? = nil) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.content = content
        self.contentID = contentID
    }

    public init(id: UUID = UUID(), filename: String, mimeType: String, data: Data) {
        self.init(id: id, filename: filename, mimeType: mimeType, content: .data(data))
    }

    /// The file's bytes once they are here.
    public var data: Data? {
        if case .data(let data) = content { data } else { nil }
    }

    public var size: Int {
        switch content {
        case .data(let data): data.count
        case .forwarded(let attachment, _): attachment.size
        case .message(_, let size): size
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, filename, mimeType, content, data, contentID
    }

    /// Attachments queued before forwarding existed carry their bytes under `data`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            filename: try container.decode(String.self, forKey: .filename),
            mimeType: try container.decode(String.self, forKey: .mimeType),
            content: try container.decodeIfPresent(Data.self, forKey: .data).map(Content.data)
                ?? container.decode(Content.self, forKey: .content),
            contentID: try container.decodeIfPresent(String.self, forKey: .contentID)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(filename, forKey: .filename)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(contentID, forKey: .contentID)
    }
}

/// Small HTML helpers for building outgoing mail.
public enum HTMLText {
    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Plain text as HTML, each line its own `dir="auto"` block so Hebrew lines read right to left.
    public static func lines(_ text: String) -> String {
        text.textLines.map { line in
            line.isEmpty ? "<div><br></div>" : "<div dir=\"auto\">\(escape(String(line)))</div>"
        }.joined()
    }
}

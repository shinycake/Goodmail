import Foundation

/// The commands Goodmail sends (RFC 3501 §6).
enum IMAPCommand: Equatable, Sendable {
    case capability
    /// Turns on TLS on a plain connection (RFC 2595 §3.1).
    case startTLS
    case login(user: String, password: String)
    /// Every mailbox, with its special-use attributes (RFC 6154).
    case list
    /// Opens a mailbox by its name on the wire, in modified UTF-7.
    case select(String)
    /// Turns on an extension, such as QRESYNC (RFC 5161).
    case enable(String)
    /// A mailbox's counters without selecting it, with its HIGHESTMODSEQ when the server has CONDSTORE (RFC 7162).
    case status(String, modSeq: Bool)
    case uidSearch(IMAPSearch)
    case uidFetch(uids: [UInt32], items: String)
    /// The selected mailbox's messages whose flags changed after `modSeq` (RFC 7162 §3.1.4), and with QRESYNC
    /// enabled, the UIDs expunged since (`VANISHED`, RFC 7162 §3.2.6).
    case uidFetchChanged(sinceModSeq: UInt64, vanished: Bool)
    /// The UIDs and flags of the selected mailbox's messages from sequence number `from` to the last.
    case fetchFlags(from: Int)
    /// Adds or removes flags, without the server echoing them back.
    case uidStore(uids: [UInt32], flags: Set<String>, add: Bool)
    /// Files copies of messages in another mailbox; the originals stay.
    case uidCopy(uids: [UInt32], mailbox: String)
    /// Moves messages to another mailbox (RFC 6851).
    case uidMove(uids: [UInt32], mailbox: String)
    /// Removes these messages for good, once they are flagged `\Deleted` (RFC 4315 §2.1).
    case uidExpunge(uids: [UInt32])
    /// Removes every message of the selected mailbox flagged `\Deleted`, for a server without UIDPLUS.
    case expunge
    /// Adds a message to a mailbox. The line announces the message as a literal of `size` bytes, which follows
    /// once the server asks for it.
    case append(mailbox: String, flags: Set<String>, message: Data)
    /// Makes a mailbox, and the ones above it in its name that don't exist yet (RFC 3501 §6.3.3).
    case create(String)
    /// Puts a mailbox among those the account is subscribed to, which is all that some mail clients list
    /// (RFC 3501 §6.3.6).
    case subscribe(String)
    /// Renames a mailbox and every mailbox under it (RFC 3501 §6.3.5).
    case rename(String, to: String)
    case delete(String)
    case logout

    /// The UID, flags, dates, envelope and threading headers of a message, and the start of its text with the headers
    /// that say how to read it, for a snippet. Reading them doesn't mark the message read.
    static func headerItems(textBytes: Int) -> String {
        "(UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)]"
            + " BODY.PEEK[TEXT]<0.\(textBytes)>)"
    }
    /// Enough of most messages' text for a snippet, even under a multipart's first headers.
    static let snippetBytes = 2048
    /// Enough for the messages whose first `snippetBytes` hold no words, as an HTML mail's style sheet can fill them.
    static let longSnippetBytes = 32768
    /// The whole message, without marking it read.
    static let messageItems = "(UID FLAGS INTERNALDATE BODY.PEEK[])"

    /// A piece of a command: text as it goes on the line, or bytes sent as a literal (RFC 3501 §4.3).
    enum Argument: Equatable, Sendable {
        case text(String)
        case literal(Data)
    }

    /// What goes on the wire: the first part, then one more each time the server answers `+` to a literal.
    /// Throws `IMAPError.unencodable` for an argument a quoted string can't carry.
    func parts(tag: String) throws -> [Data] {
        var parts: [Data] = []
        var current = Data("\(tag)".utf8)
        for argument in try arguments {
            switch argument {
            case .text(let text): current += Data(" \(text)".utf8)
            case .literal(let bytes):
                parts.append(current + Data(" {\(bytes.count)}\r\n".utf8))
                current = bytes
            }
        }
        return parts + [current + Data("\r\n".utf8)]
    }

    private var arguments: [Argument] {
        get throws {
            switch self {
            case .capability: [.text("CAPABILITY")]
            case .startTLS: [.text("STARTTLS")]
            case .login(let user, let password): [.text("LOGIN"), Self.string(user), Self.string(password)]
            case .list: [.text(#"LIST "" "*""#)]
            case .select(let mailbox): [.text("SELECT \(try Self.quoted(mailbox))")]
            case .enable(let capability): [.text("ENABLE \(capability)")]
            case .status(let mailbox, let modSeq):
                [
                    .text(
                        "STATUS \(try Self.quoted(mailbox)) (MESSAGES UIDNEXT UIDVALIDITY\(modSeq ? " HIGHESTMODSEQ" : ""))"
                    )
                ]
            case .uidSearch(let search): [.text("UID SEARCH")] + (try search.criteria)
            case .uidFetch(let uids, let items): [.text("UID FETCH \(Self.sequenceSet(uids)) \(items)")]
            case .uidFetchChanged(let modSeq, let vanished):
                [.text("UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE \(modSeq)\(vanished ? " VANISHED" : ""))")]
            case .fetchFlags(let from): [.text("FETCH \(from):* (UID FLAGS)")]
            case .uidStore(let uids, let flags, let add):
                [
                    .text(
                        "UID STORE \(Self.sequenceSet(uids)) \(add ? "+" : "-")FLAGS.SILENT (\(flags.sorted().joined(separator: " ")))"
                    )
                ]
            case .uidCopy(let uids, let mailbox):
                [.text("UID COPY \(Self.sequenceSet(uids)) \(try Self.quoted(mailbox))")]
            case .uidMove(let uids, let mailbox):
                [.text("UID MOVE \(Self.sequenceSet(uids)) \(try Self.quoted(mailbox))")]
            case .uidExpunge(let uids): [.text("UID EXPUNGE \(Self.sequenceSet(uids))")]
            case .expunge: [.text("EXPUNGE")]
            case .append(let mailbox, let flags, let message):
                [
                    .text("APPEND \(try Self.quoted(mailbox)) (\(flags.sorted().joined(separator: " ")))"),
                    .literal(message),
                ]
            case .create(let mailbox): [.text("CREATE \(try Self.quoted(mailbox))")]
            case .subscribe(let mailbox): [.text("SUBSCRIBE \(try Self.quoted(mailbox))")]
            case .rename(let mailbox, let name): [.text("RENAME \(try Self.quoted(mailbox)) \(try Self.quoted(name))")]
            case .delete(let mailbox): [.text("DELETE \(try Self.quoted(mailbox))")]
            case .logout: [.text("LOGOUT")]
            }
        }
    }

    /// Text of any kind as an argument (RFC 3501 §4.3): a quoted string, or for text one can't carry, with a line
    /// break or anything beyond ASCII, a literal of its UTF-8. A password is whatever its owner typed, in any
    /// script, and is never refused for what it is written in.
    static func string(_ text: String) -> Argument {
        guard text.unicodeScalars.allSatisfy({ $0.isASCII && $0 != "\r" && $0 != "\n" }) else {
            return .literal(Data(text.utf8))
        }
        let escaped = text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return .text("\"\(escaped)\"")
    }

    /// A quoted string, for an argument that is written on the command's line, as a mailbox's name in modified
    /// UTF-7 is. Throws `IMAPError.unencodable` for text that needs a literal.
    static func quoted(_ text: String) throws -> String {
        guard case .text(let quoted) = string(text) else { throw IMAPError.unencodable }
        return quoted
    }

    /// UIDs as ranges, such as `1:3,7`.
    static func sequenceSet(_ uids: [UInt32]) -> String {
        var ranges: [ClosedRange<UInt32>] = []
        for uid in Set(uids).sorted() {
            if let last = ranges.last, last.upperBound + 1 == uid {
                ranges[ranges.count - 1] = last.lowerBound...uid
            } else {
                ranges.append(uid...uid)
            }
        }
        return ranges.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound):\($0.upperBound)" }
            .joined(separator: ",")
    }

    /// The UIDs `1:3,7` names. A `*` in a set the server sends can't happen in `VANISHED`, so it is skipped.
    static func uids(inSequenceSet set: String) -> [UInt32] {
        set.split(separator: ",").flatMap { range -> [UInt32] in
            let bounds = range.split(separator: ":").compactMap { UInt32($0) }
            switch bounds.count {
            case 1: return bounds
            case 2: return Array(min(bounds[0], bounds[1])...max(bounds[0], bounds[1]))
            default: return []
            }
        }
    }

    /// `1-Feb-1994`. IMAP dates have no time zone; UTC is as good as any.
    static func searchDate(_ date: Date) -> String {
        date.formatted(
            Date.VerbatimFormatStyle(
                format: "\(day: .defaultDigits)-\(month: .abbreviated)-\(year: .defaultDigits)",
                locale: Locale(identifier: "en_US_POSIX"),
                timeZone: .gmt,
                calendar: Calendar(identifier: .gregorian)))
    }
}

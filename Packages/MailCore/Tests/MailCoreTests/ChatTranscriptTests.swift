import Foundation
import MailCore
import Testing

struct ChatTranscriptTests {
    private let account = AccountID(rawValue: "a")
    private let me = Contact(name: "Me", address: "me@example.com")
    private let dana = Contact(name: "Dana Levi", address: "dana@example.com")
    private let avi = Contact(name: "Avi", address: "avi@example.com")
    private let start = Date(timeIntervalSince1970: 1_791_800_000)

    private func message(
        _ id: String, from: Contact, to: [Contact]? = nil, minutes: Double, body: MessageBody? = nil,
        labels: Set<String> = [], attachments: [MailCore.Attachment] = [], inReplyTo: String? = nil
    ) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: id), threadID: "t", from: from,
            to: to ?? [from == me ? dana : me], subject: "Lunch", date: start.addingTimeInterval(minutes * 60),
            snippet: "snippet \(id)", labelIDs: labels, body: body ?? MessageBody(plain: "Text \(id)"),
            attachments: attachments, internetMessageID: "\(id)@example.com",
            references: inReplyTo.map { ["\($0)@example.com"] } ?? [])
    }

    private func transcript(_ messages: [Message]) -> ChatTranscript {
        ChatTranscript(messages: messages, accountEmail: "ME@example.com")
    }

    private func runs(_ transcript: ChatTranscript) -> [ChatTranscript.Run] {
        transcript.entries.compactMap { if case .run(let run) = $0 { run } else { nil } }
    }

    @Test func consecutiveMessagesFromOneSenderShareARun() {
        let chat = transcript([
            message("1", from: dana, minutes: 0), message("2", from: dana, minutes: 2),
            message("3", from: me, minutes: 5), message("4", from: dana, minutes: 6),
        ])
        #expect(runs(chat).map(\.side) == [.theirs, .mine, .theirs])
        #expect(runs(chat).map(\.bubbles.count) == [2, 1, 1])
        #expect(runs(chat).first?.sender == dana)
    }

    @Test func aMessageCanStartARunOfItsOwn() {
        let messages = [message("1", from: dana, minutes: 0), message("2", from: dana, minutes: 2)]
        let chat = ChatTranscript(
            messages: messages, accountEmail: "me@example.com", breakingBefore: messages[1].id)
        #expect(runs(chat).map(\.bubbles.count) == [1, 1])
    }

    @Test func myMessagesAreTheAccountsOwnOrSent() {
        let alias = Contact(name: "Me", address: "me@alias.example.com")
        let chat = transcript([message("1", from: alias, minutes: 0, labels: [SystemLabel.sent])])
        #expect(runs(chat).map(\.side) == [.mine])
        #expect(!chat.isGroup, "an alias is me, not another person")
    }

    @Test func mailFromAnAliasIsMineWithoutTheSentLabel() {
        let alias = Contact(name: "Me at Work", address: "Me@Work.example")
        let chat = ChatTranscript(
            messages: [message("1", from: dana, minutes: 0), message("2", from: alias, to: [dana], minutes: 1)],
            accountEmail: "me@example.com", aliases: [Contact(name: nil, address: "me@work.example")])
        #expect(runs(chat).map(\.side) == [.theirs, .mine])
        #expect(chat.others == [dana], "the alias is me, not another person")
    }

    @Test func aLongPauseStartsANewRunUnderATimestamp() {
        let chat = transcript([message("1", from: dana, minutes: 0), message("2", from: dana, minutes: 90)])
        #expect(chat.entries.count == 4)
        #expect(chat.entries.first == .timestamp(start))
        #expect(chat.entries[2] == .timestamp(start.addingTimeInterval(90 * 60)))
    }

    @Test func unsentDraftsAreLeftOut() {
        let chat = transcript([
            message("1", from: dana, minutes: 0), message("2", from: me, minutes: 1, labels: [SystemLabel.draft]),
        ])
        #expect(runs(chat).count == 1)
    }

    @Test func bubblesHoldTheNewWordsOnly() throws {
        let body = MessageBody(plain: "Noon works.\n\nOn Monday, Dana <dana@example.com> wrote:\n> Lunch?")
        let chat = transcript([message("1", from: me, minutes: 0, body: body)])
        let bubble = try #require(runs(chat).first?.bubbles.first)
        #expect(bubble.content == .words([.text("Noon works.")], replyingTo: nil))
    }

    @Test func aReplyToAnOlderMessageQuotesIt() throws {
        let chat = transcript([
            message("1", from: dana, minutes: 0, body: MessageBody(plain: "Lunch at noon?\nOr later?")),
            message("2", from: avi, minutes: 1),
            message("3", from: me, minutes: 2, inReplyTo: "1"),
        ])
        let reply = try #require(runs(chat).last?.bubbles.first)
        let quote = ChatTranscript.Quote(
            message: Message.ID(accountID: account, messageID: "1"), sender: dana, side: .theirs,
            excerpt: "Lunch at noon?")
        #expect(reply.content == .words([.text("Text 3")], replyingTo: quote))
    }

    @Test func aReplyToTheMessageJustAboveNeedsNoQuote() throws {
        let chat = transcript([
            message("1", from: dana, minutes: 0), message("2", from: me, minutes: 1, inReplyTo: "1"),
        ])
        let reply = try #require(runs(chat).last?.bubbles.first)
        #expect(reply.content == .words([.text("Text 2")], replyingTo: nil))
    }

    @Test func attachmentsFollowTheirMessageAsBubbles() {
        let file = MailCore.Attachment(id: "2", filename: "Plan.pdf", mimeType: "application/pdf", size: 10)
        let logo = MailCore.Attachment(id: "3", filename: "logo.png", mimeType: "image/png", size: 1, isInline: true)
        let chat = transcript([message("1", from: dana, minutes: 0, attachments: [file, logo])])
        #expect(
            runs(chat).first?.bubbles.map(\.content) == [.words([.text("Text 1")], replyingTo: nil), .attachment(file)])
    }

    @Test func aMessageWithOnlyAnAttachmentIsJustTheAttachment() {
        let file = MailCore.Attachment(id: "2", filename: "Plan.pdf", mimeType: "application/pdf", size: 10)
        let chat = transcript([message("1", from: dana, minutes: 0, body: MessageBody(plain: ""), attachments: [file])])
        #expect(runs(chat).first?.bubbles.map(\.content) == [.attachment(file)])
    }

    @Test(arguments: [
        MessageBody(plain: String(repeating: "A long paragraph. ", count: 80)),
        MessageBody(html: "<table><tr><td><table><tr><td>Sale ends today</td></tr></table></td></tr></table>"),
        MessageBody(plain: "<table><tr><td><table><tr><td>Sale ends today</td></tr></table></td></tr></table>"),
        MessageBody(plain: "---------- Forwarded message ---------\nFrom: Dana\n\nThe report."),
    ])
    func longLaidOutOrEmptyMailIsALetter(_ body: MessageBody) {
        let chat = transcript([message("1", from: dana, minutes: 0, body: body)])
        guard case .letter(let subject, let preview) = runs(chat).first?.bubbles.first?.content else {
            Issue.record("Expected a letter")
            return
        }
        #expect(subject == "Lunch")
        #expect(!preview.isEmpty)
    }

    /// Apple Mail quotes the whole message it forwards, and its plain part breaks the quote around each picture.
    @Test func aForwardQuotedWholeIsALetter() {
        let chat = transcript([message("1", from: dana, minutes: 0, body: AppleMailForward.body)])
        guard case .letter = runs(chat).first?.bubbles.first?.content else {
            Issue.record("Expected a letter")
            return
        }
    }

    @Test func aReplyToAForwardIsABubble() {
        let reply = MessageBody(
            plain: "Looks good.\n\nOn Monday, Dana <dana@example.com> wrote:\n\n> Begin forwarded message:\n> The plan")
        let chat = transcript([message("1", from: dana, minutes: 0, body: reply)])
        #expect(runs(chat).first?.bubbles.map(\.content) == [.words([.text("Looks good.")], replyingTo: nil)])
    }

    @Test(arguments: [
        "Thanks\n\n________________________________\nFrom: Dana <dana@example.com>\nSent: Monday\n\nFYI\n\n---------- Forwarded message ---------\nThe plan",
        "Thanks\n\n> On Nov 19, 2026, at 10:00, Dana <dana@example.com> wrote:\n>\n> Begin forwarded message:\n> The plan",
    ])
    func aReplyQuotingAForwardBelowItsOwnHeaderIsABubble(_ plain: String) {
        let chat = transcript([message("1", from: dana, minutes: 0, body: MessageBody(plain: plain))])
        #expect(runs(chat).first?.bubbles.map(\.content) == [.words([.text("Thanks")], replyingTo: nil)])
    }

    @Test func aForwardWithANoteIsALetter() {
        let body = MessageBody(plain: "FYI\n\n---------- Forwarded message ---------\nFrom: Avi\n\nThe plan")
        let chat = transcript([message("1", from: dana, minutes: 0, body: body)])
        guard case .letter = runs(chat).first?.bubbles.first?.content else {
            Issue.record("Expected a letter")
            return
        }
    }

    @Test func aConversationWithMoreThanOneOtherPersonIsAGroup() {
        let pair = transcript([message("1", from: dana, minutes: 0), message("2", from: me, minutes: 1)])
        let group = transcript([message("1", from: dana, to: [me, avi], minutes: 0)])
        #expect(pair.others == [dana])
        #expect(!pair.isGroup)
        #expect(group.others == [dana, avi])
        #expect(group.isGroup)
    }
}

/// What a letter shows when it opens in full.
struct ChatTranscriptLetterWordsTests {
    private func message(_ body: MessageBody, answering: Bool) -> Message {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            from: Contact(name: "Dana", address: "dana@example.com"), to: [], subject: "Re: Plan", date: .now,
            snippet: "", labelIDs: [], body: body, attachments: [], internetMessageID: "m@example.com",
            references: answering ? ["earlier@example.com"] : [])
    }

    private let receipt =
        "<table><tr><td><table><tr><td>Order 1234</td></tr></table></td></tr></table><p>Total $20</p>"

    @Test func aReplyLeavesOutTheHistoryItQuotes() {
        let body = MessageBody(
            html:
                "<div>Thanks!</div><div class=\"gmail_quote\">On Monday, Shop wrote:<blockquote>\(receipt)</blockquote></div>"
        )
        #expect(ChatTranscript.letterWords(of: message(body, answering: true)).plain == "Thanks!")
    }

    @Test func aMessageThatAnswersNothingShowsItsWholeBody() {
        #expect(
            ChatTranscript.letterWords(of: message(MessageBody(html: receipt), answering: false)).plain
                == "Order 1234\nTotal $20")
    }

    @Test func aForwardQuotedWholeShowsEveryWordOfItsHTML() {
        let words = ChatTranscript.letterWords(of: message(AppleMailForward.body, answering: false))
        #expect(words.plain.contains("Begin forwarded message:"))
        #expect(words.plain.contains("1. Transparent logo"))
        #expect(words.plain.contains("2. Navy text with a blue link."))
        #expect(words.plain.contains("7. An opaque photo."))
        #expect(!words.plain.split(separator: "\n").contains { $0.hasPrefix(">") })
        #expect(!words.plain.contains("\u{FFFC}"))
        #expect(words.runs.contains { $0.link == URL(string: "https://example.com/") })
    }

    @Test func aForwardKeepsTheMessageItForwards() {
        let note = String(repeating: "Have a look. ", count: 100)
        let body = MessageBody(
            plain: note
                + "\n\n---------- Forwarded message ---------\nFrom: Avi <avi@example.com>\n\nThe plan for Sunday")
        #expect(ChatTranscript.letterWords(of: message(body, answering: true)).plain.contains("The plan for Sunday"))
    }
}

/// A forward as Apple Mail sends it, cut down: the plain part quotes it all with `>`, except where a picture broke the
/// quote, and the HTML holds it in a blockquote.
enum AppleMailForward {
    static let body = MessageBody(
        html: """
            <html><body><br><div><br><blockquote type="cite"><div>Begin forwarded message:</div><br>\
            <div><b>From: </b>Dana &lt;dana@example.com&gt;</div><br><div><table><tr><td>\
            <img alt="logo.png" src="cid:logo"><br>1. Transparent logo</td></tr>\
            <tr><td>2. Navy text with <a href="https://example.com/">a blue link</a>.</td></tr>\
            <tr><td><img alt="photo.png" src="cid:photo">7. An opaque photo.</td></tr>\
            </table></div></blockquote></div><br></body></html>
            """,
        plain: """


            > Begin forwarded message:
            >
            > From: Dana <dana@example.com>
            >
            \u{FFFC}
            > 1. Transparent logo
            > 2. Navy text with a blue link <https://example.com/>.
            \u{FFFC}7. An opaque photo.

            """)
}

import Foundation
import MailCore
import Testing

@testable import MailUI

/// A chat reply typed and not sent is one draft for as long as it is that reply, so keeping it as the app leaves the
/// screen never leaves a second copy in Drafts.
struct ChatReplyDraftTests {
    /// The reply as typed so far, made as `draft`'s own.
    private func reply(_ text: String, of draft: ChatReplyDraft) -> Draft {
        Draft(id: draft.id, accountID: AccountID(rawValue: "a"), body: MessageBody(plain: text))
    }

    @Test func everyVersionKeptOfOneReplyIsTheSameDraft() {
        var draft = ChatReplyDraft()
        let id = draft.id
        let first = reply("On my", of: draft)
        #expect(draft.keep(first) == .save(first))
        #expect(draft == .kept(first))
        let second = reply("On my way", of: draft)
        #expect(draft.keep(second) == .save(second), "kept again, as the composer keeps a message it kept before")
        #expect(draft.id == id)
    }

    /// Each save uploads the draft to the provider again, so leaving the app twice costs one.
    @Test func aReplyAsItWasLastKeptIsNotSavedAgain() {
        var draft = ChatReplyDraft()
        let typed = reply("On my way", of: draft)
        _ = draft.keep(typed)
        #expect(draft.keep(reply("On my way", of: draft)) == nil)
        #expect(draft == .kept(typed))
        let more = reply("On my way!", of: draft)
        #expect(draft.keep(more) == .save(more), "one more character is another version")
    }

    @Test func anEmptyFieldKeepsNothing() {
        var draft = ChatReplyDraft()
        let id = draft.id
        #expect(draft.keep(nil) == nil)
        #expect(draft == .typed(id))
    }

    @Test func aReplyErasedAfterItWasKeptIsTakenBack() {
        var draft = ChatReplyDraft()
        let id = draft.id
        let typed = reply("On my way", of: draft)
        _ = draft.keep(typed)
        #expect(draft.keep(nil) == .remove(typed))
        #expect(draft.id != id, "what is typed next is another draft")
        #expect(draft.keep(nil) == nil, "and nothing of it is kept yet")
    }

    @Test func aReplyThatEndedMakesWayForAnother() {
        var draft = ChatReplyDraft()
        let id = draft.id
        _ = draft.keep(reply("On my way", of: draft))
        draft.end()
        #expect(draft.id != id)
        #expect(draft.keep(nil) == nil, "the reply that ended keeps its copy; the new one has none")
    }
}

/// What reaches the send queue as a chat reply is kept, sent, erased or left.
@MainActor
struct ChatReplyKeepingTests {
    private let account = AccountID(rawValue: "a")
    private let store = OutgoingQueue()
    private let actions: MailActions
    private let file = DraftAttachment(filename: "a.txt", mimeType: "text/plain", content: .data(Data("a".utf8)))

    init() {
        actions = MailActions(
            commands: MailCommands(store: store, replay: { _ in }), toastDuration: .seconds(60),
            undoSendDelay: { .zero })
    }

    private let dana = Contact(name: "Dana", address: "dana@example.com")

    /// The one message of the conversation, from Dana.
    private var first: Message {
        Message(
            id: Message.ID(accountID: account, messageID: "1"), threadID: "t", from: dana,
            to: [Contact(name: "Me", address: "me@example.com")], subject: "Plan",
            date: Date(timeIntervalSince1970: 1_800_000_000), labelIDs: ["INBOX"], body: MessageBody(plain: "Lunch?"),
            internetMessageID: "1@example.com")
    }

    /// The conversation as the store has it, which a sync can change under the reader.
    @MainActor
    private final class Stored {
        var messages: [Message]

        init(_ messages: [Message]) {
            self.messages = messages
        }
    }

    /// A conversation read as the account `me@example.com`, once it has taken what is `stored`: Dana's one message
    /// unless said.
    private func model(
        of stored: Stored? = nil, navigate: @escaping (Route) -> Void = { _ in }
    ) async -> ThreadViewModel {
        let stored = stored ?? Stored([first])
        let model = ThreadViewModel(
            thread: ThreadSummary(
                id: .init(accountID: account, threadID: "t"), subject: "Plan", snippet: "", sender: dana,
                date: first.date, isUnread: false, messageCount: 1, labelIDs: []),
            mailbox: .inbox, accountEmail: "me@example.com", accountColor: .blue,
            messages: {
                AsyncThrowingStream {
                    $0.yield(stored.messages)
                    $0.finish()
                }
            }, load: {}, attachmentData: { _, _ in Data() }, source: { _ in Data() }, actions: actions,
            navigate: navigate)
        await model.observe()
        return model
    }

    @Test func aReplyKeptAsTheAppLeavesTheScreenGoesToDrafts() async throws {
        let model = await model()
        model.keepChatReply((text: "On my way", attachments: [file]))
        await actions.settled()

        let kept = try #require(store.messages.first)
        #expect(store.messages.count == 1)
        #expect(kept.purpose == .saveDraft)
        #expect(kept.draft.body.plain == "On my way")
        #expect(kept.draft.attachments == [file])
        #expect(kept.draft.to.map(\.address) == ["dana@example.com"])
    }

    @Test func aReplySentAfterItWasKeptLeavesNoDraftBehind() async throws {
        let model = await model()
        model.keepChatReply((text: "On my", attachments: []))
        await actions.settled()
        let kept = try #require(store.messages.first)

        model.sendChatReply("On my way", attachments: [])
        await actions.settled()

        #expect(store.messages.map(\.purpose) == [.send], "the send takes the kept version's place in the queue")
        #expect(store.messages.first?.id == kept.id, "and is the same draft, whose saved copy the sender removes")
        #expect(store.messages.first?.draft.body.plain == "On my way")
    }

    @Test func eachTimeTheAppLeavesTheScreenTheSameDraftIsKept() async {
        let model = await model()
        model.keepChatReply((text: "On my", attachments: []))
        model.keepChatReply((text: "On my way", attachments: []))
        await actions.settled()

        #expect(store.messages.map(\.purpose) == [.saveDraft])
        #expect(store.messages.first?.draft.body.plain == "On my way")
    }

    @Test func leavingTheAppAgainWithTheReplyUnchangedSavesNothingMore() async {
        let model = await model()
        model.keepChatReply((text: "On my way", attachments: [file]))
        await actions.settled()
        // As once the draft is uploaded and off the queue.
        store.messages.removeAll()

        model.keepChatReply((text: "On my way", attachments: [file]))
        await actions.settled()
        #expect(store.messages.isEmpty, "the provider has this version already")

        model.keepChatReply((text: "On my way now", attachments: [file]))
        await actions.settled()
        #expect(store.messages.map(\.purpose) == [.saveDraft])
    }

    @Test func aReplyErasedAfterItWasKeptIsRemovedFromDrafts() async throws {
        let model = await model()
        model.keepChatReply((text: "On my way", attachments: []))
        await actions.settled()
        let kept = try #require(store.messages.first)

        model.keepChatReply(nil)
        await actions.settled()

        #expect(store.messages.map(\.purpose) == [.deleteDraft])
        #expect(store.messages.first?.id == kept.id)
    }

    /// A sync can take the conversation's last message while a reply to it is still in the field. No draft can be
    /// made of the words then, but they are still there: the version kept of them is not taken back as if erased.
    @Test func aKeptReplyWithNoMessageLeftToAnswerStaysInDrafts() async throws {
        let stored = Stored([first])
        let model = await model(of: stored)
        model.keepChatReply((text: "On my way", attachments: []))
        await actions.settled()
        let kept = try #require(store.messages.first)

        stored.messages = []
        await model.observe()
        model.keepChatReply((text: "On my way", attachments: []))
        await actions.settled()
        #expect(store.messages.map(\.purpose) == [.saveDraft], "nothing deletes the version kept")

        stored.messages = [first]
        await model.observe()
        model.keepChatReply((text: "On my way now", attachments: []))
        await actions.settled()
        #expect(store.messages.map(\.purpose) == [.saveDraft])
        #expect(store.messages.first?.id == kept.id, "and it is still the draft the reply goes on as")
        #expect(store.messages.first?.draft.body.plain == "On my way now")
    }

    @Test func nothingTypedKeepsNothing() async {
        let model = await model()
        model.keepChatReply(nil)
        model.leaveChatReply(nil)
        await actions.settled()
        #expect(store.messages.isEmpty)
    }

    @Test func aReplyLeftWithTheReaderStaysInDraftsAndTheNextIsAnotherDraft() async throws {
        let model = await model()
        model.keepChatReply((text: "On my", attachments: []))
        model.leaveChatReply((text: "On my way", attachments: []))
        await actions.settled()
        let left = try #require(store.messages.first)
        #expect(store.messages.map(\.purpose) == [.saveDraft], "one draft, as it was left")
        #expect(left.draft.body.plain == "On my way")

        model.keepChatReply((text: "Another thought", attachments: []))
        await actions.settled()
        #expect(store.messages.count == 2)
        #expect(store.messages.last?.id != left.id)
    }

    @Test func aKeptReplyOpenedInTheComposerIsStillThatDraft() async throws {
        var opened: [Route] = []
        let model = await model(navigate: { opened.append($0) })
        model.keepChatReply((text: "Let me add a table", attachments: []))
        await actions.settled()
        let kept = try #require(store.messages.first)

        model.expandChatReply("Let me add a table", attachments: [])

        guard case .compose(let draft) = try #require(opened.first) else {
            Issue.record("Expected the composer to open")
            return
        }
        #expect(draft.id == kept.id, "so what the composer saves or sends replaces the kept version")
        #expect(draft.quote != nil)
    }
}

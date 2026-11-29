import Foundation
import MailCore
import Testing

@testable import MailUI

@MainActor
struct ComposeViewModelTests {
    private let account = AccountID(rawValue: "a")

    private func model(_ draft: Draft, sent: @escaping (Draft) -> Void = { _ in }) -> ComposeViewModel {
        ComposeViewModel(draft: draft, accountEmail: "me@example.com", send: { draft, _ in sent(draft) })
    }

    @Test func suggestsForTheRecipientBeingTypedOnly() async {
        let dana = Contact(name: "Dana Levi", address: "dana@example.com")
        let daniel = Contact(name: "Daniel, Jr.", address: "dan@example.com")
        var asked: [String] = []
        let model = ComposeViewModel(
            draft: Draft(accountID: account, to: [dana]), accountEmail: "me@example.com",
            suggest: {
                asked.append($0)
                return [dana, daniel]
            }, send: { _, _ in })
        #expect(await model.suggestions(for: .to).isEmpty, "nothing typed yet")
        model.recipients.to.type("da")
        #expect(await model.suggestions(for: .to).map(\.address) == ["dan@example.com"])
        #expect(asked == ["da"])
        model.recipients.to.complete(with: daniel)
        #expect(model.recipients.to.contacts == [dana, daniel])
    }

    @Test func neverSuggestsTheAccountsTheMessageCanGoFrom() async {
        let me = Contact(name: "Me", address: "Me@Example.com")
        let other = Contact(name: "Work", address: "work@example.com")
        let dana = Contact(name: "Dana Levi", address: "dana@example.com")
        let model = ComposeViewModel(
            draft: Draft(accountID: account), accountEmail: "me@example.com",
            senders: [Account(id: account, email: "me@example.com", color: .blue, service: .gmail)],
            suggest: { _ in [me, other, dana] }, send: { _, _ in })
        model.recipients.to.type("m")
        #expect(await model.suggestions(for: .to).map(\.address) == ["work@example.com", "dana@example.com"])
    }

    @Test func filesGoWithTheMessageWithinGmailsLimit() {
        var sent: Draft?
        let model = model(
            Draft(accountID: account, to: [Contact(name: nil, address: "dana@example.com")]), sent: { sent = $0 })
        let photo = DraftAttachment(filename: "a.jpg", mimeType: "image/jpeg", data: Data(count: 10_000_000))
        let video = DraftAttachment(filename: "b.mov", mimeType: "video/quicktime", data: Data(count: 10_000_000))
        #expect(model.attach(photo))
        #expect(model.hasChanges(body: MessageBody(plain: "")), "an added file counts as a change")
        #expect(!model.attach(video), "together they'd pass 25 MB once encoded")
        model.send(body: MessageBody(plain: "Here"))
        #expect(sent?.attachments == [photo])
        model.removeAttachment(photo.id)
        #expect(model.attachments == [photo], "a sent message's files stay as they went")
    }

    @Test func anUntouchedMessageClosesQuietly() {
        let reply = Draft(
            accountID: account, to: [Contact(name: "Dana", address: "dana@example.com")], subject: "Re: Lunch")
        #expect(!model(reply).hasChanges(body: MessageBody(html: "<div dir=\"auto\"><br></div>", plain: "")))
    }

    @Test func typingOrAddressingCountsAsAChange() {
        let model = model(Draft(accountID: account))
        #expect(model.hasChanges(body: MessageBody(plain: "Hi")))
        model.recipients.to.type("dana@example.com")
        #expect(model.hasChanges(body: MessageBody(plain: "")))
    }

    @Test func aNewDraftStartsWithTheSignatureAndClosesQuietly() {
        let model = ComposeViewModel(
            draft: Draft(accountID: account), accountEmail: "me@example.com", signature: { _ in "Dana\nGoodmail" },
            send: { _, _ in })
        #expect(model.draft.body.plain == "\n\n-- \nDana\nGoodmail")
        #expect(!model.isRestored)
        #expect(!model.hasChanges(body: model.draft.body))
        #expect(model.hasChanges(body: MessageBody(plain: "Hi\n\n-- \nDana\nGoodmail")))
    }

    @Test func sharedTextStartsTheMessageAboveTheSignatureAndFollowsAChangeOfSender() {
        let personal = Account(id: account, email: "me@example.com", color: .blue, service: .gmail)
        let work = Account(id: AccountID(rawValue: "w"), email: "me@work.example", color: .orange, service: .gmail)
        let signatures = [personal.id: "Me", work.id: "Me, at work"]
        let model = ComposeViewModel(
            draft: Draft(accountID: personal.id), accountEmail: personal.email, senders: [personal, work],
            shared: "https://example.com/story", signature: { signatures[$0] }, send: { _, _ in })
        #expect(model.draft.body.plain == "\n\nhttps://example.com/story\n\n-- \nMe")
        #expect(!model.hasChanges(body: model.draft.body), "closing what was only shared asks nothing")

        let body = model.changeSender(to: SendingAddress(account: work), body: model.draft.body)
        #expect(body?.plain == "\n\nhttps://example.com/story\n\n-- \nMe, at work")
    }

    @Test func aRestoredDraftKeepsItsOwnSignature() {
        let body = MessageBody(html: "<div>Hi</div>", plain: "Hi")
        let model = ComposeViewModel(
            draft: Draft(accountID: account, body: body), accountEmail: "me@example.com", signature: { _ in "Dana" },
            send: { _, _ in })
        #expect(model.draft.body == body)
    }

    /// A reply saved in another app before a word was written is only its quote. It is still that draft, as its
    /// writer left it, not a new message to sign.
    @Test func aDraftFromDraftsWithNothingWrittenYetIsNotSignedAgain() {
        let draft = Draft(
            accountID: account, subject: "Re: Plan", body: MessageBody(html: "", plain: ""),
            quote: MessageBody(html: "<blockquote>old</blockquote>", plain: "> old"),
            savedDraft: Message.ID(accountID: account, messageID: "d1"))
        let model = ComposeViewModel(
            draft: draft, accountEmail: "me@example.com", signature: { _ in "Dana" }, send: { _, _ in })
        #expect(model.draft.body == draft.body)
        #expect(!model.isRestored)
        #expect(!model.hasChanges(body: draft.body))
    }

    @Test func aDraftFromDraftsClosesQuietlyAndSavesOrDeletesItsCopy() {
        var saved: Draft?
        var deleted: Draft?
        let draft = Draft(
            accountID: account, subject: "Plan", body: MessageBody(html: "<div>Hi</div>", plain: "Hi"),
            savedDraft: Message.ID(accountID: account, messageID: "d1"))
        let model = { () -> ComposeViewModel in
            ComposeViewModel(
                draft: draft, accountEmail: "me@example.com", signature: { _ in "Dana" },
                saveDraft: { draft, _ in saved = draft },
                deleteDraft: { deleted = $0 }, send: { _, _ in })
        }
        let saving = model()
        #expect(saving.draft.body.plain == "Hi", "no second signature")
        #expect(!saving.hasChanges(body: draft.body))
        #expect(
            saving.hasChanges(body: MessageBody(html: "<div dir=\"auto\"><b>Hi</b></div>", plain: "Hi")),
            "formatting alone counts as a change")
        #expect(saving.canSaveDraft)
        saving.saveDraft(body: MessageBody(plain: "Hi there"))
        #expect(saved?.body.plain == "Hi there")
        #expect(saved?.savedDraft == draft.savedDraft)
        model().deleteDraft()
        #expect(deleted?.savedDraft == draft.savedDraft)
    }

    @Test func autosaveKeepsTheLatestDraftAMomentAfterAnEditAndOnlyWhenItChanged() async {
        var saves: [(Draft, DraftSave)] = []
        let model = ComposeViewModel(
            draft: Draft(accountID: account), accountEmail: "me@example.com",
            saveDraft: { saves.append(($0, $1)) }, autosavePause: .zero, send: { _, _ in })
        model.edited { MessageBody(html: "<div dir=\"auto\"><br></div>", plain: "") }
        await model.settleAutosave()
        #expect(saves.isEmpty, "nothing written yet")

        model.edited { MessageBody(plain: "H") }
        model.edited { MessageBody(plain: "Hi") }
        await model.settleAutosave()
        #expect(saves.map(\.0.body.plain) == ["Hi"], "the edit made during the wait is kept with it")
        #expect(saves.map(\.1) == [.asWritten])

        model.keepNow(body: MessageBody(plain: "Hi there"))
        #expect(saves.last?.1 == .leaving, "told apart from the writer's own Save Draft")
        model.deleteDraft()
        model.edited { MessageBody(plain: "after closing") }
        await model.settleAutosave()
        #expect(saves.count == 2, "nothing is kept once it closes")
    }

    @Test func typingThatNeverRestsIsStillKept() async throws {
        var saves: [String?] = []
        let model = ComposeViewModel(
            draft: Draft(accountID: account), accountEmail: "me@example.com",
            saveDraft: { draft, _ in saves.append(draft.body.plain) }, autosavePause: .milliseconds(100),
            send: { _, _ in })
        var typed = ""
        for letter in "Hello there" {
            typed.append(letter)
            let now = typed
            model.edited { MessageBody(plain: now) }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(!saves.isEmpty, "kept while the typing went on, not once it stopped")
    }

    @Test func aMessageBackAfterAFailedSendIsKeptAgain() async {
        var saves: [String?] = []
        let model = ComposeViewModel(
            draft: Draft(accountID: account, to: [Contact(name: "", address: "a@example.com")]),
            accountEmail: "me@example.com", saveDraft: { draft, _ in saves.append(draft.body.plain) },
            autosavePause: .zero, send: { _, _ in })
        model.send(body: MessageBody(plain: "Hi"))
        model.edited { MessageBody(plain: "Hi again") }
        await model.settleAutosave()
        #expect(saves.isEmpty, "nothing is kept once it went")

        model.resumeKeeping()
        model.edited { MessageBody(plain: "Hi again") }
        await model.settleAutosave()
        #expect(saves == ["Hi again"])
    }

    @Test func closingUnchangedAfterAnAutosaveUndoesIt() async {
        var saved: [Draft] = []
        var deleted: [Draft] = []
        let fromDrafts = Draft(
            accountID: account, subject: "Plan", body: MessageBody(html: "<div>Hi</div>", plain: "Hi"),
            savedDraft: Message.ID(accountID: account, messageID: "d1"))
        for draft in [fromDrafts, Draft(accountID: account)] {
            let model = ComposeViewModel(
                draft: draft, accountEmail: "me@example.com", saveDraft: { draft, _ in saved.append(draft) },
                deleteDraft: { deleted.append($0) }, autosavePause: .zero, send: { _, _ in })
            model.keepNow(body: MessageBody(plain: "Edited"))
            model.closeUnchanged()
        }
        #expect(saved.map(\.body.plain) == ["Edited", "Hi", "Edited"], "the opened copy is put back")
        #expect(deleted.map(\.savedDraft) == [nil], "the new one's kept copy is removed")
    }

    @Test func theSignatureFollowsTheSenderUntilTheWriterTypes() {
        let personal = Account(id: account, email: "me@example.com", color: .blue, service: .gmail)
        let work = Account(id: AccountID(rawValue: "w"), email: "me@work.example", color: .orange, service: .gmail)
        let signatures = [personal.id: "Me", work.id: "Me, at work"]
        let model = ComposeViewModel(
            draft: Draft(accountID: personal.id), accountEmail: personal.email, senders: [personal, work],
            signature: { signatures[$0] }, send: { _, _ in })
        #expect(model.canChangeSender)

        let body = model.changeSender(to: SendingAddress(account: work), body: model.draft.body)
        #expect(body?.plain == "\n\n-- \nMe, at work")
        #expect(model.draft.accountID == work.id)
        #expect(model.accountEmail == "me@work.example")
        #expect(!model.hasChanges(body: model.draft.body))

        #expect(
            model.changeSender(
                to: SendingAddress(account: personal), body: MessageBody(plain: "Hi\n\n-- \nMe, at work"))
                == nil)
        #expect(model.draft.accountID == personal.id, "the account changes; the typed text stays")
    }

    @Test func repliesStayInTheirAccount() {
        let personal = Account(id: account, email: "me@example.com", color: .blue, service: .gmail)
        let work = Account(id: AccountID(rawValue: "w"), email: "me@work.example", color: .orange, service: .gmail)
        let model = ComposeViewModel(
            draft: Draft(accountID: personal.id, threadID: "t1"), accountEmail: personal.email,
            senders: [personal, work], send: { _, _ in })
        #expect(!model.canChangeSender)
    }

    @Test func aReplyCanSwitchAmongItsAccountsAliasesKeepingItsBody() {
        let alias = Contact(name: "Dana at Work", address: "dana@work.example")
        let personal = Account(id: account, email: "me@example.com", color: .blue, service: .gmail, aliases: [alias])
        let model = ComposeViewModel(
            draft: Draft(accountID: personal.id, threadID: "t1", alias: alias), accountEmail: personal.email,
            senders: [personal], signature: { _ in "Me" }, send: { _, _ in })
        #expect(model.fromAddress == "dana@work.example")
        #expect(model.canChangeSender)

        #expect(model.changeSender(to: SendingAddress(account: personal), body: model.draft.body) == nil)
        #expect(model.draft.alias == nil)
        #expect(model.fromAddress == "me@example.com")
    }

    @Test func aRestoredDraftAlwaysAsksBeforeClosing() {
        var draft = Draft(accountID: account, to: [Contact(name: nil, address: "dana@example.com")])
        draft.body = MessageBody(html: "<div dir=\"auto\">Hi</div>", plain: "Hi")
        #expect(model(draft).hasChanges(body: draft.body), "Undo brought it back; closing would lose it")
    }

    @Test func sendsOnlyToAddresses() {
        var sent: [Draft] = []
        let model = model(Draft(accountID: account)) { sent.append($0) }
        model.recipients.to.type("dana")
        #expect(!model.canSend)
        model.send(body: MessageBody(plain: "Hi"))
        #expect(sent.isEmpty)

        model.recipients.to.type("Dana Levi <dana@example.com>, avi@example.com")
        #expect(model.canSend)
        model.send(body: MessageBody(plain: "Hi"))
        #expect(sent.first?.to.map(\.address) == ["dana@example.com", "avi@example.com"])
        #expect(sent.first?.body.plain == "Hi")
    }
}

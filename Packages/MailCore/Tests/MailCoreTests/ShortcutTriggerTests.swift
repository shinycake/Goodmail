import Foundation
import Testing

@testable import MailCore

/// Each Shortcuts trigger fires on the email it names, and on nothing else.
struct ShortcutTriggerTests {
    private typealias Mail = MailConditionTests

    private static let invite = Attachment(id: "2", filename: "invite.ics", mimeType: "text/calendar", size: 900)
    private static let pdf = Attachment(id: "3", filename: "Report.pdf", mimeType: "application/pdf", size: 9000)

    @Test func newEmailFiresOnAnyEmail() {
        #expect(ShortcutTrigger.newEmail.fires(on: Mail.message(body: "Hi")))
        #expect(ShortcutTrigger.newEmail.fires(on: Mail.listed()))
    }

    @Test(arguments: [
        (ShortcutTrigger.reply, Mail.message(subject: "Re: Lunch", body: "Sure")),
        (.attachment, Mail.message(body: "Attached", attachments: [pdf])),
        (.code, Mail.message(subject: "Sign in", body: "Your verification code is 482913.")),
        (.code, Mail.message(subject: "קוד האימות שלך: 482913", body: "")),
        (.invitation, Mail.message(subject: "Invitation: Standup", body: "", attachments: [invite])),
        (.receipt, Mail.message(subject: "Your order", body: "Total: $65.08")),
    ])
    func aTriggerFiresOnTheEmailItNames(trigger: ShortcutTrigger, mail: MailFacts) {
        #expect(trigger.fires(on: mail))
    }

    @Test(arguments: [ShortcutTrigger.reply, .attachment, .code, .invitation, .receipt, .newsletter])
    func aPlainNoteSetsOffOnlyNewEmail(trigger: ShortcutTrigger) {
        let note = Mail.message(subject: "Lunch?", body: "Are you free on Sunday?")
        #expect(!trigger.fires(on: note))
    }

    @Test func aPromoCodeIsntASignInCode() {
        #expect(!ShortcutTrigger.code.fires(on: Mail.message(subject: "Sale", body: "Use promo code 482913 today")))
    }

    @Test func anInvitationIsKnownByItsFileWhateverItsType() {
        let octet = Attachment(id: "4", filename: "Meeting.ICS", mimeType: "application/octet-stream", size: 900)
        #expect(ShortcutTrigger.invitation.fires(on: Mail.message(body: "", attachments: [octet])))
    }

    /// What only the body tells, a conversation only listed so far can't set off; its subject still can.
    @Test func aListedConversationIsJudgedByItsRow() {
        #expect(!ShortcutTrigger.receipt.fires(on: Mail.listed()))
        #expect(!ShortcutTrigger.newsletter.fires(on: Mail.listed()))
        #expect(ShortcutTrigger.reply.fires(on: Mail.listed(subject: "Re: Your order")))
    }

    @Test func firedKeepsOnlyTheTurnedOnTriggersInTheirOrder() {
        let mail = Mail.message(subject: "Re: Invoice", body: "Total: $12.00", attachments: [Self.pdf])
        #expect(
            ShortcutTrigger.fired(by: mail, among: [.receipt, .newEmail, .attachment]) == [
                .newEmail, .attachment, .receipt,
            ])
        #expect(ShortcutTrigger.fired(by: mail, among: []).isEmpty)
    }
}

import Foundation
import Testing

@testable import MailCore

/// Which messages a long conversation catches the reader up on, and what the model reads of them.
struct CatchUpTests {
    let own: Set<String> = ["me@example.com"]

    func message(_ id: String, from: String, name: String? = nil, unread: Bool = true, text: String = "Hi")
        -> Message
    {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: id), threadID: "t",
            from: Contact(name: name, address: from), subject: "Review", date: .now,
            labelIDs: unread ? ["UNREAD"] : [], body: MessageBody(plain: text))
    }

    @Test func theUnreadSinceTheFirstUnreadLeavingOutTheReadersOwn() throws {
        let messages = [
            message("1", from: "dana@example.com", unread: false),
            message("2", from: "dana@example.com", name: "Dana"),
            message("3", from: "me@example.com"),
            message("4", from: "avi@example.com", name: "Avi"),
            message("5", from: "dana@example.com", name: "Dana"),
        ]
        let new = try #require(CatchUp.newMessages(in: messages, own: own))
        #expect(new.first.messageID == "2")
        #expect(new.ids.map(\.messageID) == ["2", "4", "5"])
        #expect(new.senders == ["Dana", "Avi"])
    }

    @Test func twoNewMessagesAreReadInAMoment() {
        let messages = [message("1", from: "dana@example.com"), message("2", from: "avi@example.com")]
        #expect(CatchUp.newMessages(in: messages, own: own) == nil)
        #expect(CatchUp.newMessages(in: [message("1", from: "a@example.com", unread: false)], own: own) == nil)
    }

    @Test func theModelReadsTheNewestFirstWhenTheyreLong() throws {
        let long = String(repeating: "x", count: 3000)
        let messages = (1...8).map { message("\($0)", from: "dana@example.com", name: "Dana", text: "\($0)" + long) }
        let new = try #require(CatchUp.newMessages(in: messages, own: own))
        let transcript = CatchUp.transcript(of: new, in: messages)
        #expect(transcript.text.count <= CatchUp.mostCharacters + 60)
        #expect(transcript.text.hasPrefix("From Dana:\n5"))
        #expect(transcript.text.contains("From Dana:\n8"))
        #expect(transcript.words.hasPrefix("5x"))
    }

    @Test func onlyPointsNamingWhoWroteAreKept() throws {
        let messages = [
            message("1", from: "dana@example.com", name: "Dana Levi"),
            message("2", from: "avi@example.com", name: "Avi"),
            message("3", from: "avi@example.com", name: "Avi"),
        ]
        let new = try #require(CatchUp.newMessages(in: messages, own: own))
        let points = [
            CatchUp.Point(who: "Dana", said: "Moved it."), CatchUp.Point(who: "Avi", said: "Sent slides."),
            CatchUp.Point(who: "IT Department", said: "Your password expires."),
        ]
        #expect(CatchUp.attributed(points, to: new).map(\.who) == ["Dana", "Avi"])
    }
}

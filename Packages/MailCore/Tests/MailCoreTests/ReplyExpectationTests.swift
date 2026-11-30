import Testing

@testable import MailCore

/// A sent message expects an answer when its new words ask a question or for something.
struct ReplyExpectationTests {
    @Test(arguments: [
        "Are you free on Thursday?",
        "Please confirm the delivery address.",
        "Let me know what works for you.",
        "מתי נוח לך?",
        "אשמח לתשובה עד יום חמישי",
        "Could you send the slides before the meeting.",
    ])
    func asks(words: String) {
        #expect(ReplyExpectation(newWords: words) == .expected)
    }

    @Test(arguments: ["Thanks, got it!", "תודה רבה", "Sounds good."])
    func closes(words: String) {
        #expect(ReplyExpectation(newWords: words) == .notExpected)
    }

    @Test(arguments: [
        "Here are the photos from the trip: https://photos.example/album?id=42",
        "Attached is the signed contract.",
    ])
    func saysNeither(words: String) {
        #expect(ReplyExpectation(newWords: words) == .unclear)
    }
}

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
        "ותעדכן אותי מחר",
        "תוכל לשלוח את הקובץ",
    ])
    func asks(words: String) {
        #expect(ReplyExpectation(newWords: words) == .expected)
    }

    @Test(arguments: [
        "Thanks, got it!", "תודה רבה", "Sounds good.", "Thanks! Let me know if you need anything else.",
    ])
    func closes(words: String) {
        #expect(ReplyExpectation(newWords: words) == .notExpected)
    }

    @Test(arguments: [
        "Here are the photos from the trip: https://photos.example/album?id=42",
        "Attached is the signed contract.",
        // Phrases inside other words, or said the other way round, ask nothing.
        "I'll scan your passport and send it.",
        "אי אפשר להגיע מחר",
        "See www.example.com/?q=1 for the details.",
        "The form is at example.com/apply?step=2 now.",
    ])
    func saysNeither(words: String) {
        #expect(ReplyExpectation(newWords: words) == .unclear)
    }
}

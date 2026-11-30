import Foundation

/// What a subject is about, without the words replies and forwards put before it.
public enum Subject {
    /// "Dinner Thursday" for "Re: Fwd: RE[2]: Dinner Thursday", in the languages mail clients write them in. A
    /// subject that is nothing but prefixes stays as it was.
    public static func withoutPrefixes(_ subject: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = trimmed.replacing(
            /^(?i)(?:\s*(?:re|fwd?|aw|wg|sv|tr|השב|תגובה|הועבר|העבר)\s*(?:\[\d+\])?\s*:\s*)+/, with: "")
        return topic.isEmpty ? trimmed : topic
    }
}

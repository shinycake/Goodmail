public import Foundation
public import MailCore
import Synchronization

/// Reads which times an email names are the reader's events with Apple's on-device model. Any failure (Apple
/// Intelligence off or missing, a language it doesn't read such as Hebrew, a refusal, a timeout) is `.unread`, and
/// the rules decide. What the model said of an email is kept while the app runs, so reopening a conversation offers
/// its chip at once.
public final class ModelEventReader: EventReader {
    private let engine: SenseEngine
    private let timeZone: @Sendable () -> TimeZone
    private let now: @Sendable () -> Date
    /// The model's answers, by email. Emptied once it holds `kept`, which is more than anyone reads in a sitting.
    private let readings = Mutex<[EventEmail: EventReading]>([:])
    private static let kept = 64

    /// `timeZone` is the one dates are written in for the model; `now` is when "today" is for it.
    public init(
        engine: SenseEngine, timeZone: @escaping @Sendable () -> TimeZone = { .current },
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.engine = engine
        self.timeZone = timeZone
        self.now = now
    }

    public func events(in email: EventEmail) async -> EventReading {
        if let kept = readings.withLock({ $0[email] }) { return kept }
        let request = EventPrompt.request(for: email, timeZone: timeZone(), now: now())
        guard let answer = try? await engine.respond(request) else { return .unread }
        let reading = EventReading.read(answer.value.events(among: min(email.times.count, EventPrompt.most)))
        readings.withLock { readings in
            if readings.count >= Self.kept { readings.removeAll() }
            readings[email] = reading
        }
        return reading
    }
}

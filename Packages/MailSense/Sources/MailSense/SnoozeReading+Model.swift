public import Foundation
public import MailCore

/// Reads emails for smart snooze: Apple's data detector finds the dates, then Apple's model says which matter, what
/// they are and when to come back. When no model can (no Apple Intelligence, a language it doesn't read such as
/// Hebrew, or it declines), the detector's dates come back before each, so the times still come from the email.
public struct ModelSnoozeReader: SnoozeReader {
    private let engine: SenseEngine
    private let locale: @Sendable () -> Locale
    private let now: @Sendable () -> Date

    /// `locale` is the app's, which names are written in; `now` is when "today" is for the model.
    public init(
        engine: SenseEngine, locale: @escaping @Sendable () -> Locale = { .current },
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.engine = engine
        self.locale = locale
        self.now = now
    }

    public func read(_ email: SnoozeContext) async -> SnoozeReading? {
        let candidates = await SnoozeCandidates.find(in: email)
        guard !Task.isCancelled else { return nil }
        guard !candidates.isEmpty else { return .empty }
        let locale = locale()
        let request = SnoozePrompt.request(for: email, candidates: candidates, locale: locale, now: now())
        do {
            let answer = try await engine.respond(request.request)
            return SnoozeReading(
                candidates: candidates,
                picks: answer.value.snoozePicks(of: candidates, namesInAppLanguage: request.namesInAppLanguage),
                source: answer.model == .onDevice ? .onDevice : .privateCloud)
        } catch .cancelled {
            return nil
        } catch {
            return .detected(candidates)
        }
    }
}

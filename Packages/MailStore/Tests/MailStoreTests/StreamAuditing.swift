import Testing

@testable import MailStore

/// Holds every stream a test starts to the tables it names (`StreamAudit`, ADR-048): a stream whose query reads a
/// table it didn't name, as it starts or over the data the test leaves, fails the test.
struct StreamAuditing: TestTrait, SuiteTrait, TestScoping {
    let isRecursive = true

    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable @concurrent () async throws -> Void
    ) async throws {
        let audit = StreamAudit()
        try await StreamAudit.$current.withValue(audit) { try await function() }
        for violation in audit.violations().map(\.description).sorted() { Issue.record("\(violation)") }
    }
}

extension Trait where Self == StreamAuditing {
    static var auditedStreams: Self { Self() }
}

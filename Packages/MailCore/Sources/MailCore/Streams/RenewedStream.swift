/// A stream whose answer also changes with the time, such as what's old enough to suggest: `make` makes it again at
/// each `span` on `clock`, and the values of the one made last come through. It ends when one ends or fails, or when
/// whoever follows it stops.
public func renewed<Value: Sendable, C: Clock>(
    every span: C.Duration, on clock: C, _ make: @escaping @Sendable () -> AsyncThrowingStream<Value, any Error>
) -> AsyncThrowingStream<Value, any Error> {
    AsyncThrowingStream { continuation in
        // The stream owns the task: stopping the stream cancels it, and its end finishes the stream.
        let following = Task {
            do {
                while try await followUntilRenewal(make(), into: continuation, for: span, on: clock) {}
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in following.cancel() }
    }
}

/// Passes on `stream`'s values until `span` runs out, `true`, or until it ends, `false`.
private func followUntilRenewal<Value: Sendable, C: Clock>(
    _ stream: AsyncThrowingStream<Value, any Error>,
    into continuation: AsyncThrowingStream<Value, any Error>.Continuation,
    for span: C.Duration, on clock: C
) async throws -> Bool {
    try await withThrowingTaskGroup(of: Bool.self) { group in
        group.addTask {
            for try await value in stream { continuation.yield(value) }
            return false
        }
        group.addTask {
            try await clock.sleep(for: span)
            return true
        }
        defer { group.cancelAll() }
        return try await group.next() ?? false
    }
}

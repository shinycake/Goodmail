/// Something a process makes once and then shares, as an open database: made when first asked for, by one try however
/// many ask meanwhile, and kept once made. A try that failed is not kept. Whoever asks next tries again, so a failure
/// that passes, as a file still locked, doesn't last as long as the process does.
public actor MadeOnce<Value: Sendable> {
    private enum State {
        /// Never asked for, or the last try failed.
        case missing
        /// Being made, for everyone who asks meanwhile.
        case making(Task<Value, any Error>)
        case made(Value)
    }

    private var state = State.missing
    private let make: @Sendable () async throws -> Value

    public init(_ make: @escaping @Sendable () async throws -> Value) {
        self.make = make
    }

    /// The value, made now unless it already was. Throws what making it threw, to everyone who waited on that try.
    public func value() async throws -> Value {
        switch state {
        case .made(let value):
            return value
        case .making(let making):
            return try await making.value
        case .missing:
            // Owned by `state` until it ends, and awaited here and by everyone who asks meanwhile. Nothing cancels
            // it: the value is for all of them, not only for whoever asked first.
            let making = Task { @concurrent [make] in try await make() }
            state = .making(making)
            do {
                let value = try await making.value
                state = .made(value)
                return value
            } catch {
                state = .missing
                throw error
            }
        }
    }
}

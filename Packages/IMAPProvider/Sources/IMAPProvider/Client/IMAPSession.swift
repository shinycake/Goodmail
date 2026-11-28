import Foundation
import MailCore

/// The account's IMAP connection: opened and logged in on first use, opened again when the server has hung up, and
/// lent to one operation at a time, since an operation selects a folder and then reads it.
actor IMAPSession {
    private enum State {
        case disconnected
        case connected(IMAPConnection)
    }

    private var state = State.disconnected
    /// Opens this session's connections, and any other the account needs, such as the one that waits in IDLE.
    nonisolated let connector: IMAPConnector
    private var queue = SerialQueue()

    init(
        credentials: IMAPCredentials, security: MailServer.Security,
        connect: @escaping @Sendable () async throws -> any MailTransport
    ) {
        connector = IMAPConnector(credentials: credentials, security: security, connect: connect)
    }

    /// Runs `operation` after every operation started before it. Servers drop idle connections, saying BYE, ending
    /// the stream or leaving a socket that fails on the next write; whichever way, the connection closes, and
    /// `operation` runs once more on a new one.
    ///
    /// So an operation can run again over a change the server made and never answered for. Reads and flag changes
    /// come out the same. A move or an expunge finds its messages gone the second time and has nothing left to do,
    /// which a Delete Forever, finding nothing in Trash, reports as `ProviderError.rejected`: the outbox answers
    /// that by fetching the thread as the server has it. A COPY or an APPEND files a second copy, which shows as one
    /// message, since threads count copies once.
    func run<T: Sendable>(_ operation: @escaping @Sendable (IMAPConnection) async throws -> T) async throws -> T {
        try await queue.run {
            let connection = try await self.connection()
            do {
                return try await operation(connection)
            } catch {
                guard await connection.state == .closed, !Task.isCancelled else { throw error }
                await self.disconnect()
                return try await operation(try await self.connection())
            }
        }.value
    }

    private func disconnect() async {
        if case .connected(let connection) = state { await connection.close() }
        state = .disconnected
    }

    private func connection() async throws -> IMAPConnection {
        if case .connected(let connection) = state, await connection.state != .closed { return connection }
        await disconnect()
        let connection = try await connector.open()
        state = .connected(connection)
        return connection
    }
}

import Foundation
import MailCore

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A byte stream to an IMAP or SMTP server that can turn on TLS in place, as STARTTLS asks. Production uses
/// `StreamTransport`; tests replay a transcript.
protocol MailTransport: Sendable {
    /// Writes `bytes`, all of them, within `timeout`, and throws when they haven't gone by then. `send(_:)` is how
    /// everything is written: it keeps each write small enough for the timeout to mean a connection that stopped.
    func write(_ bytes: Data, timeout: Duration) async throws
    /// The next bytes from the server, empty once it has closed the connection. Throws when none come within
    /// `timeout`, as from a server that has gone away without closing the connection.
    func receive(timeout: Duration) async throws -> Data
    /// Starts TLS on the open connection, checking the server's certificate against its host name.
    func startTLS() async throws
    /// Closes the connection. Closing it again does nothing.
    func close() async
}

extension MailTransport {
    /// Sends `data` a piece at a time, each with a minute to go out. A write's timeout is a deadline for all of its
    /// bytes, so a message sent as one write had to upload within the minute: 20 MB on a slow uplink never could,
    /// at any retry, however steadily it went. Piece by piece the minute measures progress instead of size, and
    /// only an uplink that carries less than a piece in a minute fails.
    ///
    /// A send stops before its next piece once the task it runs in is cancelled. An SMTP send runs in its caller's
    /// task, so cancelling the caller stops the message there. An IMAP command doesn't: it runs in a task of its
    /// connection's queue (`IMAPConnection.exclusively`), which the caller's cancellation never reaches, so an
    /// upload to a folder goes on to its end like any other IMAP command, whatever became of the caller.
    func send(_ data: Data) async throws {
        var rest = data[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            let piece = rest.prefix(MailTransportLimits.pieceSize)
            try await write(Data(piece), timeout: MailTransportLimits.stall)
            rest = rest.dropFirst(piece.count)
        }
    }
}

/// How long a connection may make no progress, and how much one write carries.
enum MailTransportLimits {
    /// A connection that doesn't take a piece of a send within this has stopped, and so has an SMTP server that
    /// doesn't answer a command.
    static let stall = Duration.seconds(60)
    /// 64 KB: at the slowest rate that still passes, about a kilobyte a second, even a 2G uplink keeps going.
    static let pieceSize = 64 * 1024
}

#if canImport(Network)
    /// A connection over a URLSession stream task, which can start TLS before the first byte, for
    /// `MailServer.Security.tls`, or in the middle of the connection, for STARTTLS. The Network framework's
    /// connections can't do the second, so one transport serves both.
    struct StreamTransport: MailTransport {
        private let task: URLSessionStreamTask

        /// Opens a connection to `server`. With `.tls`, TLS starts before the first byte; with `.startTLS`, the
        /// protocol starts it once the server agrees.
        init(to server: MailServer) {
            task = URLSession.shared.streamTask(withHostName: server.host, port: Int(server.port))
            task.resume()
            if server.security == .tls { task.startSecureConnection() }
        }

        // Both bridge the completion handlers through `firstReply`, not the SDK's async forms: CFNetwork can call
        // a handler twice, which traps the SDK's checked continuation.
        func write(_ bytes: Data, timeout: Duration) async throws {
            let seconds = timeout.inSeconds
            try await firstReply { reply in
                task.write(bytes, timeout: seconds) { error in reply(error.map { .failure($0) } ?? .success(())) }
            }
        }

        func receive(timeout: Duration) async throws -> Data {
            let seconds = timeout.inSeconds
            return try await firstReply { reply in
                task.readData(ofMinLength: 1, maxLength: 64 * 1024, timeout: seconds) { data, _, error in
                    reply(error.map { .failure($0) } ?? .success(data ?? Data()))
                }
            }
        }

        func startTLS() async throws {
            task.startSecureConnection()
        }

        /// A stream task stays open, socket and all, until it is closed: dropping the transport doesn't close it.
        func close() async {
            task.closeWrite()
            task.closeRead()
            task.cancel()
        }
    }
#endif

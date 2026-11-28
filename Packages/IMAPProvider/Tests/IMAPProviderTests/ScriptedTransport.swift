import Foundation

@testable import IMAPProvider

/// Replays an IMAP conversation: the bytes sent must spell the next `C:` line, in however many writes, as a stream
/// carries them, and each receive returns the server lines up to the next command, in chunks of `chunkSize` bytes to
/// exercise framing. A `-- dropped` line fails the socket from there on. A `-- silent` line is a server with nothing
/// to say: a read waits until the client sends something or closes the connection, as a server in IDLE does. An
/// `-- after 90` line is a server that takes 90 seconds over its next line: a read that waits less times out.
actor ScriptedTransport: MailTransport {
    enum Step {
        case client(String)
        case server(String)
        /// The socket fails, as one the server dropped while it was idle does: sending or reading throws.
        case dropped
        /// The server says nothing until the client does.
        case silent
        /// The server takes this long over what it says next.
        case slow(Duration)
    }

    /// What a socket the server dropped throws: `Network.NWError` 57, socket is not connected.
    static let notConnected = NSError(domain: "Network.NWError", code: 57)
    /// What a read throws when nothing came within its timeout.
    static let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)

    struct Unexpected: Error, CustomStringConvertible {
        let description: String
    }

    private var steps: [Step]
    private var pending = Data()
    private let chunkSize: Int
    /// Each write, as text.
    private(set) var sent: [String] = []
    /// The bytes written toward the next `C:` line.
    private var written = Data()
    /// Whether the client closed the connection.
    private(set) var isClosed = false
    /// A read waiting out a `-- silent` step.
    private var silence: CheckedContinuation<Void, Never>?

    init(_ steps: [Step], chunkSize: Int = .max) {
        self.steps = steps
        self.chunkSize = chunkSize
    }

    /// `C: ` and `S: ` lines, each sent or answered with CRLF. A line may hold more CRLFs, written `\r\n`.
    init(transcript: String, chunkSize: Int = .max) {
        let steps = transcript.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line -> Step? in
            if line.hasPrefix("C: ") { return .client(String(line.dropFirst(3)).replacing("\\r\\n", with: "\r\n")) }
            if line.hasPrefix("S: ") { return .server(String(line.dropFirst(3)).replacing("\\r\\n", with: "\r\n")) }
            if line == "-- dropped" { return .dropped }
            if line == "-- silent" { return .silent }
            if let seconds = Int(line.trimmingPrefix("-- after ")), line.hasPrefix("-- after ") {
                return .slow(.seconds(seconds))
            }
            return nil
        }
        self.init(steps, chunkSize: chunkSize)
    }

    func write(_ bytes: Data, timeout: Duration) async throws {
        if case .dropped = steps.first { throw Self.notConnected }
        sent.append(String(decoding: bytes, as: UTF8.self))
        written.append(bytes)
        guard case .client(let line) = steps.first, Data((line + "\r\n").utf8).starts(with: written) else {
            let text = String(decoding: written, as: UTF8.self)
            throw Unexpected(description: "sent \(text.debugDescription), expected \(String(describing: steps.first))")
        }
        guard written.count == line.utf8.count + 2 else { return }
        written = Data()
        steps.removeFirst()
        endSilence()
    }

    /// Expects a `C: <TLS>` step.
    func startTLS() async throws {
        try await write(Data("<TLS>\r\n".utf8), timeout: .zero)
    }

    func close() async {
        isClosed = true
        endSilence()
    }

    func receive(timeout: Duration) async throws -> Data {
        if pending.isEmpty, case .silent = steps.first {
            steps.removeFirst()
            await withCheckedContinuation { silence = $0 }
        }
        if isClosed { throw Self.notConnected }
        if pending.isEmpty, case .dropped = steps.first { throw Self.notConnected }
        if pending.isEmpty, case .slow(let wait) = steps.first {
            guard wait <= timeout else { throw Self.timedOut }
            steps.removeFirst()
        }
        while pending.isEmpty, case .server(let line) = steps.first {
            pending.append(Data((line + "\r\n").utf8))
            steps.removeFirst()
        }
        let chunk = pending.prefix(chunkSize)
        pending.removeFirst(chunk.count)
        return Data(chunk)
    }

    private func endSilence() {
        silence?.resume()
        silence = nil
    }
}

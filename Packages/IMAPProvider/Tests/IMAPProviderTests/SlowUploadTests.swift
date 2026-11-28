import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// An uplink that carries `bytesPerSecond`, on a clock of its own so no test waits. A write that would take longer
/// than its timeout fails, as a stream task's does, and past `stallsAfter` bytes nothing moves at all.
private actor Uplink: MailTransport {
    struct TimedOut: Error {}

    private let bytesPerSecond: Int
    private let stallsAfter: Int?
    private(set) var writes: [Data] = []
    /// How long the writes that finished took.
    private(set) var elapsed = Duration.zero
    /// Runs as each write arrives, with how many came before it.
    private let onWrite: @Sendable (Int) async -> Void

    init(bytesPerSecond: Int, stallsAfter: Int? = nil, onWrite: @escaping @Sendable (Int) async -> Void = { _ in }) {
        self.bytesPerSecond = bytesPerSecond
        self.stallsAfter = stallsAfter
        self.onWrite = onWrite
    }

    var received: Data { writes.reduce(into: Data()) { $0 += $1 } }

    func write(_ bytes: Data, timeout: Duration) async throws {
        await onWrite(writes.count)
        if let stallsAfter, received.count + bytes.count > stallsAfter { throw TimedOut() }
        let taken = Duration.seconds(Double(bytes.count) / Double(bytesPerSecond))
        guard taken <= timeout else { throw TimedOut() }
        elapsed += taken
        writes.append(bytes)
    }

    func receive(timeout: Duration) async throws -> Data { Data() }
    func startTLS() async throws {}
    func close() async {}
}

/// A write's timeout is a deadline for all its bytes, so a message goes out a piece at a time and each piece gets
/// the minute: what fails a send is an uplink that stops moving, not a message too big to upload in a minute.
struct SlowUploadTests {
    @Test(arguments: [
        (1, [1]), (65_536, [65_536]), (65_537, [65_536, 1]), (200_000, [65_536, 65_536, 65_536, 3_392]),
    ])
    func aSendGoesOutInPiecesOfAtMost64KB(count: Int, pieces: [Int]) async throws {
        let uplink = Uplink(bytesPerSecond: 1_000_000)
        let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
        try await uplink.send(data)
        #expect(await uplink.writes.map(\.count) == pieces)
        #expect(await uplink.received == data, "every byte, once, in order")
    }

    /// 20 MB at 100 KB a second takes over three minutes.
    @Test func aMessageThatTakesLongerThanAMinuteGoesWhileItKeepsMoving() async throws {
        let uplink = Uplink(bytesPerSecond: 100_000)
        let message = Data(repeating: 7, count: 20_000_000)
        try await uplink.send(message)
        #expect(await uplink.elapsed > .seconds(180))
        #expect(await uplink.received.count == message.count)
    }

    @Test func anUplinkThatStopsMovingFailsTheSendAtThePieceThatStalled() async throws {
        let uplink = Uplink(bytesPerSecond: 100_000, stallsAfter: 1_000_000)
        await #expect(throws: Uplink.TimedOut.self) {
            try await uplink.send(Data(repeating: 7, count: 20_000_000))
        }
        #expect(await uplink.received.count == 15 * 65_536, "the pieces before the stall went, and none after")
    }

    /// The send runs in a task of its own, which is cancelled while its second piece is going out. The uplink never
    /// fails a write for it, so it is the send that stops, before the third.
    @Test func aCancelledSendStopsBeforeItsNextPiece() async throws {
        let (secondPieces, secondPieceArrived) = AsyncStream<Void>.makeStream()
        let (cancellations, sendWasCancelled) = AsyncStream<Void>.makeStream()
        let uplink = Uplink(bytesPerSecond: 1_000_000) { earlier in
            guard earlier == 1 else { return }
            secondPieceArrived.yield()
            for await _ in cancellations { break }
        }
        let sending = Task { try await uplink.send(Data(repeating: 7, count: 500_000)) }

        for await _ in secondPieces { break }
        sending.cancel()
        sendWasCancelled.yield()

        await #expect(throws: CancellationError.self) { try await sending.value }
        #expect(await uplink.writes.count == 2)
    }

    private static let largeMessage =
        "From: dana@icloud.com\r\nTo: noa@example.com\r\nMessage-ID: <big@icloud.com>\r\n\r\n"
        + String(repeating: String(repeating: "x", count: 76) + "\r\n", count: 2_600)

    @Test func aLargeMessageGoesToSMTPInPieces() async throws {
        let submission = SMTPTests.submission.split(separator: "\n").map(String.init)
        let transcript =
            submission.prefix(13)
            + [
                "C: MAIL FROM:<dana@icloud.com>", "S: 250 OK", "C: RCPT TO:<noa@example.com>", "S: 250 OK",
                "C: DATA", "S: 354 Go ahead",
                "C: " + Self.largeMessage.replacing("\r\n", with: "\\r\\n") + ".",
                "S: 250 Message accepted", "C: QUIT", "S: 221 Bye",
            ]
        let transport = ScriptedTransport(transcript: transcript.joined(separator: "\n"))
        let client = SMTPClient(credentials: IMAPClientTests.credentials, security: .startTLS) { transport }

        try await client.send(try #require(SMTPEnvelope(Data(Self.largeMessage.utf8))))

        let message = await transport.sent.filter {
            $0.hasPrefix("From:") || $0.hasPrefix("x") || $0.hasSuffix(".\r\n")
        }
        #expect(message.map(\.utf8.count) == [65_536, 65_536, 65_536, Self.largeMessage.utf8.count + 3 - 3 * 65_536])
    }

    @Test func aLargeDraftGoesToTheFolderInPieces() async throws {
        let transport = ScriptedTransport(
            transcript: [
                IMAPClientTests.login,
                #"C: A5 APPEND "Drafts" (\Draft \Seen) {\#(Self.largeMessage.utf8.count)}"#,
                "S: + go",
                "C: " + Self.largeMessage.replacing("\r\n", with: "\\r\\n"),
                "S: A5 OK [APPENDUID 4 8] APPEND completed",
            ].joined(separator: "\n"))
        let session = IMAPSession(credentials: IMAPClientTests.credentials, security: .tls) { transport }
        let client = IMAPClient(
            accountID: IMAPClientTests.account, session: session,
            smtp: SMTPClient(credentials: IMAPClientTests.credentials, security: .startTLS) { transport },
            index: MemoryIndex())

        let saved = try await client.saveDraft(Data(Self.largeMessage.utf8), inThread: nil, replacing: nil)

        #expect(saved?.messageID == MessageKey(folder: "Drafts", uidValidity: 4, uid: 8).rawValue)
        #expect(await transport.sent.count { $0.utf8.count == 65_536 } == 3)
    }
}

/// RFC 5321 §4.5.3.2.6 gives a server ten minutes to answer the end of a message, because one that is slow to
/// accept a large message has usually accepted it: giving up after the usual minute sends it a second time.
struct SMTPAcceptanceTests {
    private static func submission(waiting seconds: Int, before line: String) -> String {
        SMTPTests.submission.split(separator: "\n").map(String.init)
            .flatMap { $0 == line ? ["-- after \(seconds)", $0] : [$0] }
            .joined(separator: "\n")
    }

    private func send(_ transcript: String) async throws {
        let transport = ScriptedTransport(transcript: transcript)
        let client = SMTPClient(credentials: IMAPClientTests.credentials, security: .startTLS) { transport }
        try await client.send(try #require(SMTPEnvelope(Data(SMTPTests.message.utf8))))
    }

    @Test func aServerSlowToAcceptTheMessageIsWaitedFor() async throws {
        try await send(Self.submission(waiting: 590, before: "S: 250 Message accepted"))
    }

    @Test func aServerThatNeverAcceptsTheMessageFailsTheSendAfterTenMinutes() async throws {
        await #expect(throws: ScriptedTransport.timedOut) {
            try await send(Self.submission(waiting: 601, before: "S: 250 Message accepted"))
        }
    }

    @Test func anyOtherReplyStillHasAMinute() async throws {
        await #expect(throws: ScriptedTransport.timedOut) {
            try await send(Self.submission(waiting: 61, before: "S: 354 End data with <CR><LF>.<CR><LF>"))
        }
    }
}

/// A stream task takes its timeouts in seconds, and reads 0 as no timeout at all.
struct StreamTimeoutTests {
    @Test(arguments: [
        (Duration.seconds(60), 60.0), (.milliseconds(500), 0.5), (.milliseconds(1_250), 1.25), (.seconds(600), 600.0),
    ])
    func aTimeoutKeepsItsFractionOfASecond(timeout: Duration, seconds: Double) {
        #expect(abs(timeout.inSeconds - seconds) < 1e-9)
    }
}

import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// A quoted string carries only ASCII (RFC 3501 §4.3), so a user name or password with any other letter goes to
/// LOGIN as a literal of its UTF-8, which the server asks for before it is sent.
struct LoginEncodingTests {
    @Test(arguments: [
        (
            "abcd-efgh \"x\\y\"",
            #"""
            S: * OK ready
            C: A1 LOGIN "dana@example.com" "abcd-efgh \"x\\y\""
            S: A1 OK done
            """#
        ),
        (
            "sécret→",
            #"""
            S: * OK ready
            C: A1 LOGIN "dana@example.com" {10}
            S: + go ahead
            C: sécret→
            S: A1 OK done
            """#
        ),
    ])
    func aPasswordLogsInQuotedWhenItIsASCIIAndAsALiteralWhenItIsnt(password: String, transcript: String) async throws {
        let transport = ScriptedTransport(transcript: transcript)
        let connection = try await IMAPConnection(transport: transport, security: .tls)
        try await connection.login(user: "dana@example.com", password: password)
        #expect(await connection.state == .authenticated)
    }

    @Test func aUserNameGoesAsALiteralTooEachOnceTheServerAsksForIt() async throws {
        let transport = ScriptedTransport(
            transcript: """
                S: * OK ready
                C: A1 LOGIN {17}
                S: + go ahead
                C: dána@example.com {10}
                S: + go ahead
                C: sécret→
                S: A1 OK done
                """)
        let connection = try await IMAPConnection(transport: transport, security: .tls)
        try await connection.login(user: "dána@example.com", password: "sécret→")
        #expect(await connection.state == .authenticated)
    }

    /// The server can refuse as soon as it sees the literal announced, without asking for it.
    @Test(arguments: [
        "S: + go ahead\nC: sécret→\nS: A1 NO [AUTHENTICATIONFAILED] Invalid credentials",
        "S: A1 NO [AUTHENTICATIONFAILED] Invalid credentials",
    ])
    func aRefusedPasswordThatIsntASCIIIsAWrongPassword(refusal: String) async throws {
        let transport = ScriptedTransport(
            transcript: "S: * OK ready\nC: A1 LOGIN \"dana@example.com\" {10}\n" + refusal)
        let connection = try await IMAPConnection(transport: transport, security: .tls)
        await #expect(throws: IMAPError.authenticationFailed) {
            try await connection.login(user: "dana@example.com", password: "sécret→")
        }
    }

    /// SMTP's AUTH PLAIN is base64, which carries any password, so the whole sign-in goes through.
    @Test func anAccountSignsInWithAPasswordThatIsntASCII() async throws {
        let settings = MailServerSettings(
            imap: MailServer(host: "imap.example.com", port: 993, security: .tls),
            smtp: MailServer(host: "smtp.example.com", port: 465, security: .tls),
            username: "dana@example.com")
        let imap = ScriptedTransport(
            transcript: """
                S: * OK ready
                C: A1 LOGIN "dana@example.com" {10}
                S: + go ahead
                C: sécret→
                S: A1 OK done
                C: A2 LOGOUT
                S: * BYE
                S: A2 OK
                """)
        let smtp = ScriptedTransport(
            transcript: """
                S: 220 smtp.example.com ESMTP
                C: EHLO goodmail.app
                S: 250-smtp.example.com
                S: 250 AUTH PLAIN
                C: AUTH PLAIN AGRhbmFAZXhhbXBsZS5jb20Ac8OpY3JldOKGkg==
                S: 235 OK
                C: QUIT
                S: 221 Bye
                """)
        let signIn = IMAPSignIn(secrets: SignInTests.MemorySecrets()) { server in
            server.host.hasPrefix("imap") ? imap : smtp
        }
        let account = AccountID(rawValue: "other")
        try await signIn.signIn(settings: settings, password: "sécret→", accountID: account)
        #expect(try signIn.login(for: account) == IMAPLogin(settings: settings, password: "sécret→"))
    }
}

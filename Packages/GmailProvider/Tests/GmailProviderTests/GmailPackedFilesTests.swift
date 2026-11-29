import Foundation
import MailCore
import Testing

@testable import GmailProvider

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Gmail lists a `winmail.dat` without its bytes, and a message's text with them: the files packed inside either are
/// listed, and fetched out of what holds them.
struct GmailPackedFilesTests {
    private let keychain = InMemorySecretStore()

    private func client() async throws -> (GmailClient, FixtureHTTPClient) {
        let http = FixtureHTTPClient([
            "/token": [.init(fixture: "token-exchange")],
            "/gmail/v1/users/me/threads/18f0e1": [.init(fixture: "thread-18f0e1-packed")],
            "/gmail/v1/users/me/messages/w1/attachments/ANGtnef": [.init(fixture: "attachment-tnef")],
            "/gmail/v1/users/me/messages/u1": [.init(fixture: "message-u1-full")],
        ])
        let session = try await OAuthSession.signIn(
            client: .gmail, code: "4/abc", pkce: .generate(), http: http, keychain: keychain
        ).session
        return (GmailClient(session: session, http: http), http)
    }

    @Test func aWinmailDatIsListedAsTheFilesInsideIt() async throws {
        let (gmail, _) = try await client()
        let messages = try await gmail.messages(inThread: "18f0e1")
        let message = try #require(messages.first { $0.id.messageID == "w1" })
        let file = try #require(message.attachments.only)
        #expect(file.id == "1#1")
        #expect(file.filename == "Budget 2027.xlsx")
        #expect(file.mimeType == "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
        #expect(try await gmail.data(for: file, in: message.id) == Data("PK\u{3}\u{4} budget".utf8))
    }

    @Test func aFileUuencodedIntoTheTextIsFetchedFromTheMessage() async throws {
        let (gmail, http) = try await client()
        let messages = try await gmail.messages(inThread: "18f0e1")
        let message = try #require(messages.first { $0.id.messageID == "u1" })
        #expect(message.body.plain == "Log attached.")
        let file = try #require(message.attachments.only)
        #expect(file.id == "0#1")
        #expect(file.filename == "log.txt")
        #expect(try await gmail.data(for: file, in: message.id) == Data("log!\n".utf8))
        let refetch = try #require(http.requests.last?.url)
        #expect(refetch.path().hasSuffix("/messages/u1"))
        #expect(refetch.query()?.contains("format=full") == true)
    }
}

extension Array {
    fileprivate var only: Element? { count == 1 ? first : nil }
}

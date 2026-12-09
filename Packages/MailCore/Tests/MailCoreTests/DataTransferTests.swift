import Foundation
import MailCore
import Testing

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// `URLSession`'s `HTTPClient` answer, against a stand-in server that runs inside the session.
@Suite(.timeLimit(.minutes(1)))
struct DataTransferTests {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StandInServer.self]
        return URLSession(configuration: configuration)
    }()

    private func data(from url: URL) async throws -> (Data, HTTPURLResponse) {
        try await Self.session.data(for: URLRequest(url: url))
    }

    @Test func answersTheBodyAndStatus() async throws {
        let (data, response) = try await data(from: StandInServer.answering)
        #expect(response.statusCode == 201)
        #expect(String(decoding: data, as: UTF8.self) == "hello")
    }

    @Test func aReplyWithoutABodyAnswersEmpty() async throws {
        let (data, response) = try await data(from: StandInServer.empty)
        #expect(response.statusCode == 204)
        #expect(data.isEmpty)
    }

    @Test func aCallerCancelledBeforeAskingGetsCancelled() async {
        let request = Task {
            // Ends only by the cancellation below, so the request is made by a caller already cancelled.
            try? await Task.sleep(for: .seconds(3600))
            return try await data(from: StandInServer.silent)
        }
        request.cancel()
        #expect(Self.wasCancelled(await request.result))
    }

    @Test func aCallerCancelledWhileTheServerIsWorkingGetsCancelled() async {
        var started = StandInServer.waitingStarted.makeAsyncIterator()
        let request = Task { try await data(from: StandInServer.waiting) }
        await started.next()
        request.cancel()
        #expect(Self.wasCancelled(await request.result))
    }

    private static func wasCancelled(_ outcome: Result<(Data, HTTPURLResponse), any Error>) -> Bool {
        guard case .failure(let error) = outcome, let urlError = error as? URLError else { return false }
        return urlError.code == .cancelled
    }
}

/// Answers `answering` with 201 and "hello" and `empty` with a bare 204. Never answers `silent` or `waiting`, so
/// only a cancellation ends them, and tells `waitingStarted` when it starts on `waiting`.
private final class StandInServer: URLProtocol {
    static let answering = URL(string: "https://stand-in.test/answer")!
    static let empty = URL(string: "https://stand-in.test/empty")!
    static let silent = URL(string: "https://stand-in.test/silent")!
    static let waiting = URL(string: "https://stand-in.test/waiting")!
    /// Only one test asks for `waiting`.
    static let (waitingStarted, waitingStarts) = AsyncStream<Void>.makeStream()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stand-in.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch url {
        case Self.answering: answer(url, status: 201, body: Data("hello".utf8))
        case Self.empty: answer(url, status: 204, body: nil)
        case Self.waiting: Self.waitingStarts.yield()
        default: break
        }
    }

    override func stopLoading() {}

    private func answer(_ url: URL, status: Int, body: Data?) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

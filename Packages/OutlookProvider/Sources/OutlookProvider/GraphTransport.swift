import Foundation
import MailCore

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// Authorized Microsoft Graph requests for one account, retried when Graph is throttling or briefly down.
struct GraphTransport: Sendable {
    static let baseURL = URL(string: "https://graph.microsoft.com/v1.0/")!

    let session: OAuthSession
    let http: any HTTPClient
    /// The waits before each retry of a throttled or failed request.
    let retryDelays: [Duration]
    /// Graph lets an app run four requests at once against one mailbox and throttles the rest, so every request
    /// for this account queues here. The provider is one per account, and so is its transport.
    private let gate = RequestGate(limit: Self.concurrentRequests)

    static let concurrentRequests = 4

    func get<Response: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Response {
        let url = Self.baseURL.appending(path: path)
        return try await get(query.isEmpty ? url : url.appending(queryItems: query))
    }

    /// A URL Graph handed back whole, such as a page's `@odata.nextLink`. `pageSize` asks for pages of up to that
    /// many items; `nil` leaves the size to Graph. A link carries its query but no headers, so every page of a walk
    /// asks again.
    func get<Response: Decodable>(_ url: URL, pageSize: Int? = nil) async throws -> Response {
        let data = try await send(url, method: "GET", payload: nil, pageSize: pageSize)
        return try JSONDecoder.graph.decode(Response.self, from: data)
    }

    /// Sends `body` as JSON, its keys sorted so a request reads the same every time.
    @discardableResult
    func send(
        _ url: URL, method: String, json body: some Encodable, replay: Replay = .safe
    ) async throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try await send(
            url, method: method, payload: (try encoder.encode(body), "application/json"), replay: replay)
    }

    /// The raw reply, for requests whose answer isn't JSON or isn't read. Only Graph itself is sent the account's
    /// token: a URL that came back from elsewhere, such as a tampered page token, is refused.
    @discardableResult
    func send(
        _ url: URL, method: String, payload: (data: Data, type: String)?, replay: Replay = .safe,
        pageSize: Int? = nil
    ) async throws -> Data {
        guard url.absoluteString.hasPrefix(Self.baseURL.absoluteString) else { throw ProviderError.rejected }
        return try await sendRetrying(replay: replay) {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(try await session.validAccessToken())", forHTTPHeaderField: "Authorization")
            request.setValue(Self.preferences(pageSize: pageSize), forHTTPHeaderField: "Prefer")
            if let payload {
                request.setValue(payload.type, forHTTPHeaderField: "Content-Type")
                request.httpBody = payload.data
            }
            return request
        }
    }

    /// Sends the request `request` builds, built again for each try, and tries again after a wait while Graph is
    /// throttling or briefly down, as far as `replay` allows.
    @discardableResult
    func sendRetrying(replay: Replay, _ request: () async throws -> URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            let request = try await request()
            let (data, response) = try await gate.run { [request] in try await http.data(for: request) }
            if (200..<300).contains(response.statusCode) { return data }
            let error = GraphError(status: response.statusCode, body: String(decoding: data, as: UTF8.self))
            guard replay.allowsRetry(after: error.retryable), attempt < retryDelays.count else { throw error }
            try await Task.sleep(for: Self.wait(after: response, planned: retryDelays[attempt]))
            attempt += 1
        }
    }
}

extension GraphTransport {
    /// The `Prefer` header: IDs that survive a move to another folder, so a moved message keeps its place in the
    /// store, and with `pageSize`, pages of up to that many items (`odata.maxpagesize`), as one list of preferences
    /// (RFC 7240 §2).
    static func preferences(pageSize: Int?) -> String {
        ([#"IdType="ImmutableId""#] + (pageSize.map { ["odata.maxpagesize=\($0)"] } ?? [])).joined(separator: ", ")
    }

    /// The longest a throttled request waits for Graph's `Retry-After` before trying again.
    static let longestWait = Duration.seconds(60)

    /// The planned wait, or longer when Graph says in `Retry-After` how long its throttle lasts.
    static func wait(after response: HTTPURLResponse, planned: Duration) -> Duration {
        guard let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init), seconds > 0 else {
            return planned
        }
        return min(max(planned, .seconds(seconds)), longestWait)
    }
}

public struct GraphError: Error, Equatable {
    public let status: Int
    public let body: String

    /// Throttling and server errors, which Graph asks clients to retry after a wait.
    var retryable: RetryableFailure? {
        switch status {
        case 429: .throttled
        case 500, 502, 503, 504: .serverError
        default: nil
        }
    }
}

extension JSONDecoder {
    /// Graph's dates are ISO 8601, with or without fractional seconds.
    static let graph: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601) { return date }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                return date
            }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        return decoder
    }()
}

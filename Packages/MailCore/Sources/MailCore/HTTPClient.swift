public import Foundation

#if canImport(FoundationNetworking)
    public import FoundationNetworking  // URLSession on Linux
#endif

/// The network seam. Production uses `URLSession`; tests replay recorded fixtures.
public protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: HTTPClient {
    /// The request's body and response, through `DataTransfer` rather than the SDK's async `data(for:delegate:)`.
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await DataTransfer.run(request, in: self)
    }
}

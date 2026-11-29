public import Foundation

/// A MIME part as a provider delivers it, with its transfer encoding already undone. Providers build this tree;
/// `MailCore` decides what is body and what is attachment, the same way for every provider.
public struct MIMEPart: Sendable {
    public var partID: String
    public var mimeType: String
    /// Header names are as sent; look them up with `header(_:)`.
    public var headers: [(name: String, value: String)]
    public var filename: String
    /// The decoded content, or `nil` when the provider left it to fetch on demand.
    public var data: Data?
    public var size: Int
    public var fetchToken: String?
    public var parts: [MIMEPart]

    public init(
        partID: String,
        mimeType: String,
        headers: [(name: String, value: String)] = [],
        filename: String = "",
        data: Data? = nil,
        size: Int = 0,
        fetchToken: String? = nil,
        parts: [MIMEPart] = []
    ) {
        self.partID = partID
        self.mimeType = mimeType.lowercased()
        self.headers = headers
        self.filename = filename
        self.data = data
        self.size = size
        self.fetchToken = fetchToken
        self.parts = parts
    }

    /// A message with nothing in it: no headers, no body and no attachments, for a provider that returns a message
    /// without its content.
    public static let empty = MIMEPart(partID: "", mimeType: "multipart/mixed")

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// This part or the one below it with `partID`, as an attachment names its part.
    public func part(withID partID: String) -> MIMEPart? {
        self.partID == partID ? self : parts.lazy.compactMap { $0.part(withID: partID) }.first
    }

    /// The `charset` parameter of the Content-Type header.
    var charset: String? {
        header("Content-Type").flatMap { HeaderValue($0).parameters["charset"] }
    }

    var isAttachmentDisposition: Bool {
        header("Content-Disposition")?.lowercased().hasPrefix("attachment") == true
    }

    var contentID: String? {
        header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
    }
}

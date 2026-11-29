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

    /// This part or the one below it with `partID`, as an attachment names its part. A file packed inside a part
    /// (`PackedFiles`) is read out of that part's bytes, as a part of its own.
    public func part(withID partID: String) -> MIMEPart? {
        if let part = sentPart(withID: partID) { return part }
        guard let address = PackedFiles.address(of: partID), let container = sentPart(withID: address.container)
        else { return nil }
        let files = container.packedFiles
        return files.indices.contains(address.number - 1)
            ? container.packedPart(files[address.number - 1], number: address.number) : nil
    }

    private func sentPart(withID partID: String) -> MIMEPart? {
        self.partID == partID ? self : parts.lazy.compactMap { $0.sentPart(withID: partID) }.first
    }

    /// The files packed inside this part: a `winmail.dat`'s, known by how its bytes start, or those written into
    /// its plain text.
    var packedFiles: [PackedFile] {
        guard let data else { return [] }
        if TNEF.isTNEF(data) { return TNEF.files(in: data) }
        guard mimeType == "text/plain" else { return [] }
        return UUEncoded.split(TextDecoding.string(from: data, declaredCharset: charset)).files
    }

    /// The `number`th file packed inside this part, as a part of its own, fetched as this one is.
    func packedPart(_ file: PackedFile, number: Int) -> MIMEPart {
        MIMEPart(
            partID: PackedFiles.id(container: partID, number: number), mimeType: file.mimeType,
            filename: file.filename, data: file.data, size: file.data.count, fetchToken: fetchToken)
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

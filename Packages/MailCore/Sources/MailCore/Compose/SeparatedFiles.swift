public import Foundation

/// A file taken out of a written message, to be added to it on its own, for a provider that can't take the whole
/// message in one request.
public struct SeparatedFile: Equatable, Sendable {
    public let filename: String
    public let mimeType: String
    public let data: Data
    /// The `Content-ID` a picture the body shows is named by, without angle brackets.
    public let contentID: String?
    /// Whether the body shows the file in place, as a quoted picture.
    public let isInline: Bool
}

extension MIMEWriter {
    /// `raw`, a message `message(for:)` wrote, without its files, and the files, in the order it holds them. A file
    /// is a part with a `Content-Disposition`, as every one this writer writes has and no part of its body does.
    /// What is left keeps the message's headers and its body's bytes as they were written.
    public static func separatingFiles(_ raw: Data) -> (message: Data, files: [SeparatedFile]) {
        var files: [SeparatedFile] = []
        // A message that is a file itself, which this writer never writes, has nothing to leave behind.
        guard let message = withoutFiles(MIMEEntity(Array(raw)[...]), depth: 0, adding: &files) else {
            return (raw, [])
        }
        return (Data(message), files)
    }

    /// The entity without the files under it, or `nil` when it is a file itself.
    private static func withoutFiles(_ entity: MIMEEntity, depth: Int, adding files: inout [SeparatedFile]) -> [UInt8]?
    {
        guard let boundary = entity.boundary, depth < 32 else {
            guard let disposition = entity.header("Content-Disposition") else { return Array(entity.raw) }
            files.append(
                SeparatedFile(
                    filename: entity.filename ?? "Attachment", mimeType: entity.contentType.mimeType,
                    data: entity.decodedBody,
                    contentID: entity.header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")),
                    isInline: HeaderValue(disposition).value.lowercased() == "inline"))
            return nil
        }
        var kept = MIMEEntity.parts(of: entity.body, boundary: boundary).compactMap {
            withoutFiles($0, depth: depth + 1, adding: &files)
        }
        // A multipart holds at least one part (RFC 2046 §5.1.1).
        if kept.isEmpty { kept = [Array("Content-Type: text/plain; charset=utf-8\r\n\r\n".utf8)] }
        let delimiter = Array("--\(boundary)\r\n".utf8)
        var bytes = Array(entity.raw[..<entity.body.startIndex])
        for part in kept { bytes += delimiter + part + [0x0D, 0x0A] }
        bytes += Array("--\(boundary)--\r\n".utf8)
        return bytes
    }
}

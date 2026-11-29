public import Foundation

/// A file sent inside another part rather than as a part of its own: one of a `winmail.dat`'s (`TNEF`), or one
/// written into a message's text (`UUEncoded`).
public struct PackedFile: Equatable, Sendable {
    public let filename: String
    public let mimeType: String
    public let data: Data

    /// `mimeType` when the sender gave one, else the type the name's extension goes by.
    init(filename: String, mimeType: String?, data: Data) {
        self.filename = filename
        self.mimeType = mimeType.flatMap { $0.contains("/") ? $0.lowercased() : nil } ?? Self.type(of: filename)
        self.data = data
    }

    private static func type(of filename: String) -> String {
        let suffix = filename.split(separator: ".").last.map { $0.lowercased() } ?? ""
        return types[filename.contains(".") ? suffix : ""] ?? "application/octet-stream"
    }

    private static let types = [
        "pdf": "application/pdf", "doc": "application/msword", "xls": "application/vnd.ms-excel",
        "ppt": "application/vnd.ms-powerpoint",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation", "rtf": "application/rtf",
        "zip": "application/zip", "txt": "text/plain", "csv": "text/csv", "htm": "text/html", "html": "text/html",
        "ics": "text/calendar", "vcf": "text/vcard", "eml": "message/rfc822", "msg": "application/vnd.ms-outlook",
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "bmp": "image/bmp",
        "tif": "image/tiff", "tiff": "image/tiff", "heic": "image/heic", "webp": "image/webp", "svg": "image/svg+xml",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "mp4": "video/mp4", "mov": "video/quicktime",
    ]
}

/// Where a packed file is: its attachment's ID is its container's part ID, `#`, and its number among the files the
/// container holds, from 1. The container is fetched as any part is, and the file read out of it.
public enum PackedFiles {
    /// The ID of the `number`th file the part `container` holds.
    static func id(container: String, number: Int) -> String { "\(container)#\(number)" }

    /// The container's part ID and the file's number, for a packed file's attachment ID; `nil` for any other.
    public static func address(of attachmentID: String) -> (container: String, number: Int)? {
        guard let mark = attachmentID.lastIndex(of: "#"),
            let number = Int(attachmentID[attachmentID.index(after: mark)...]),
            number > 0
        else { return nil }
        return (String(attachmentID[..<mark]), number)
    }

    /// The bytes of the packed file `attachmentID` names, read out of the bytes of the `winmail.dat` holding it.
    public static func data(of attachmentID: String, inTNEF data: Data) -> Data? {
        guard let number = address(of: attachmentID)?.number else { return nil }
        let files = TNEF.files(in: data)
        return files.indices.contains(number - 1) ? files[number - 1].data : nil
    }

    /// `files` as the attachments of the part `container`, fetched as it is, by its `fetchToken`.
    public static func attachments(_ files: [PackedFile], in container: String, fetchToken: String?) -> [Attachment] {
        files.enumerated().map { index, file in
            Attachment(
                id: id(container: container, number: index + 1), filename: file.filename, mimeType: file.mimeType,
                size: file.data.count, fetchToken: fetchToken)
        }
    }
}

extension Message {
    /// The `winmail.dat` files it lists, for a provider that lists a message's files before their bytes are fetched.
    public var tnefContainers: [Attachment] {
        attachments.filter { TNEF.isContainer(mimeType: $0.mimeType, filename: $0.filename) }
    }

    /// The message with each of its `tnefContainers` whose bytes are in `fetched`, by attachment ID, replaced by the
    /// files inside it. One not fetched, or holding no file, stays listed as it is.
    public func unpackingTNEF(_ fetched: [String: Data]) -> Message {
        var message = self
        message.attachments = attachments.flatMap { attachment in
            guard TNEF.isContainer(mimeType: attachment.mimeType, filename: attachment.filename),
                let data = fetched[attachment.id], case let files = TNEF.files(in: data), !files.isEmpty
            else { return [attachment] }
            return PackedFiles.attachments(files, in: attachment.id, fetchToken: attachment.fetchToken)
        }
        return message
    }
}

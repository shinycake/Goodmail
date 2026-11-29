public import Foundation

/// The bytes of the files and pictures one draft sends on from messages the provider holds, kept from one writing
/// of it to the next. A draft is saved again each time its writer pauses, and every save carries them; without this
/// each save would download them again. Only the draft written last is kept, so what is held is never more than
/// one message's files.
struct FetchedFiles {
    private var draft: Draft.ID?
    private var bytes: [DraftAttachment.ID: Data] = [:]

    /// The bytes of `file` of `draft`, once `keep` was given them.
    func bytes(of file: DraftAttachment.ID, in draft: Draft.ID) -> Data? {
        self.draft == draft ? bytes[file] : nil
    }

    /// Keeps the bytes of `file` of `draft`, letting go of any other draft's.
    mutating func keep(_ data: Data, of file: DraftAttachment.ID, in draft: Draft.ID) {
        if self.draft != draft { self = FetchedFiles() }
        self.draft = draft
        bytes[file] = data
    }
}

extension MIMEPart {
    /// The files and pictures of a message `MIMEWriter` wrote, each under the ID of the draft's file it was
    /// written from, which `MIMEWriter.fileIDHeader` carries.
    var writtenFiles: [DraftAttachment.ID: Data] {
        var files = parts.reduce(into: [:]) { files, part in files.merge(part.writtenFiles) { first, _ in first } }
        if let id = header(MIMEWriter.fileIDHeader).flatMap(UUID.init(uuidString:)), let data { files[id] = data }
        return files
    }
}

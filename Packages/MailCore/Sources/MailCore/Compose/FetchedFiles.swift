public import Foundation

/// The bytes of the files and pictures one draft sends on from messages the provider holds, kept from one writing
/// of it to the next. A draft is saved again each time its writer pauses, and every save carries them; without this
/// each save would download them again. Only the draft written last is kept, so what is held is never more than
/// one message's files, and they are let go once it is sent or thrown away.
struct FetchedFiles {
    private var held: (draft: Draft.ID, bytes: [DraftAttachment.ID: Data])?

    /// The bytes of `file` of `draft`, once `keep` was given them.
    func bytes(of file: DraftAttachment.ID, in draft: Draft.ID) -> Data? {
        held?.draft == draft ? held?.bytes[file] : nil
    }

    /// Keeps the bytes of `file` of `draft`, letting go of any other draft's.
    mutating func keep(_ data: Data, of file: DraftAttachment.ID, in draft: Draft.ID) {
        if held?.draft != draft { held = (draft, [:]) }
        held?.bytes[file] = data
    }

    /// Lets go of what is kept of `draft`, which won't be written again.
    mutating func release(_ draft: Draft.ID) {
        if held?.draft == draft { held = nil }
    }
}

extension MIMEPart {
    /// The bytes of each of `files` that a message `MIMEWriter` wrote from them carries, and of no file the draft
    /// has since let go of. A part is the file whose ID it bears in `MIMEWriter.fileIDHeader`. A part that bears none, in a copy an older version wrote or one a
    /// service wrote out again in its own words, is the picture of its `Content-ID`, or else the file of its name.
    func bytes(ofWritten files: [DraftAttachment]) -> [DraftAttachment.ID: Data] {
        var marked: [DraftAttachment.ID: Data] = [:]
        var unmarked: [MIMEPart] = []
        for leaf in leaves {
            guard let data = leaf.data else { continue }
            if let id = leaf.header(MIMEWriter.fileIDHeader).flatMap(UUID.init(uuidString:)) {
                marked[id] = marked[id] ?? data
            } else {
                unmarked.append(leaf)
            }
        }
        for file in files where marked[file.id] == nil {
            let index = unmarked.firstIndex { part in
                if let contentID = file.contentID {
                    return part.contentID?.caseInsensitiveCompare(contentID) == .orderedSame
                }
                return !part.filename.isEmpty && part.filename == file.filename
            }
            // Each part is one file, so two files of one name are told apart by their order.
            if let index { marked[file.id] = unmarked.remove(at: index).data }
        }
        return marked.filter { id, _ in files.contains { $0.id == id } }
    }

    /// The parts that hold content, in the order they are written.
    private var leaves: [MIMEPart] { parts.isEmpty ? [self] : parts.flatMap(\.leaves) }
}

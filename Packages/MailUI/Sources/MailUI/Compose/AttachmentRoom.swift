import Foundation
import MailCore

/// The files one message carries, held under what Gmail accepts (`ComposeViewModel.attachmentLimit`), however they
/// come: picked, dropped, pasted or shared.
extension Array where Element == DraftAttachment {
    /// How many more bytes of files the message can take.
    var room: Int {
        ComposeViewModel.attachmentLimit - reduce(0) { $0 + $1.size }
    }

    /// Adds the file unless it would take the message past the limit. Returns whether it was added.
    mutating func attachIfRoom(_ file: DraftAttachment) -> Bool {
        guard file.size <= room else { return false }
        append(file)
        return true
    }
}

/// A file on disk for a message, measured before it is read: only one that fits in the room the message has left is
/// read into memory, so a long video is never loaded whole just to be turned away.
nonisolated enum MeasuredFile: Equatable, Sendable {
    case fits(Data)
    /// It would take the message past its limit, and none of it was read.
    case tooLarge

    /// The file at `url` against `room` bytes; `nil` when it can't be measured or read.
    init?(at url: URL, room: Int) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        guard size <= room else {
            self = .tooLarge
            return
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        self = .fits(data)
    }
}

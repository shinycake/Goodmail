import Foundation

/// The copy the Files picker makes of a picked file for the app. The picker makes it rather than the app reading the
/// file where it is, because a file in iCloud or another app's storage has to be downloaded first: the picker does
/// that with its own progress, which the reader can cancel, and says so when it can't.
///
/// The copy is the app's to delete, and nothing else ever would. It is deleted when the last reference to this goes,
/// so on every path alike: the file attached, turned away for its size, unreadable, or never reached because the
/// message it was for has gone.
nonisolated final class PickedFile: Sendable {
    let url: URL

    /// Takes over the picker's copy at `url`.
    init(copy url: URL) {
        self.url = url
    }

    deinit {
        // On whichever thread lets go last, the main one included: it unlinks one file in the app's own temporary
        // folder, which touches no network and takes no longer for gigabytes.
        try? FileManager.default.removeItem(at: url)
    }

    /// The copy against `room` bytes, read only when it fits; `nil` when it can't be measured or read. The caller
    /// holds this for as long as the call takes, so the copy is there to read.
    func measured(room: Int) -> MeasuredFile? {
        MeasuredFile(at: url, room: room)
    }
}

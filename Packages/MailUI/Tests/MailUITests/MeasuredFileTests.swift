import Foundation
import Testing

@testable import MailUI

/// A file is read for a message only once its size on disk says the message has room for it.
struct MeasuredFileTests {
    private func file(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeasuredFileTests-\(UUID().uuidString)")
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    @Test(arguments: [0, 1, 10])
    func aFileThatFitsIsRead(bytes: Int) throws {
        #expect(MeasuredFile(at: try file(bytes: bytes), room: 10) == .fits(Data(repeating: 7, count: bytes)))
    }

    @Test(arguments: [0, 10, -5])
    func aFilePastTheRoomIsTurnedAwayUnread(room: Int) throws {
        #expect(MeasuredFile(at: try file(bytes: 11), room: room) == .tooLarge)
    }

    @Test func aFileThatIsNotThereIsNeither() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "MeasuredFileTests-\(UUID().uuidString)")
        #expect(MeasuredFile(at: missing, room: 10) == nil)
    }
}

/// The Files picker hands over a copy of each picked file, which is the app's to delete: it goes when the app lets go
/// of it, whatever became of the file.
struct PickedFileTests {
    private func copy(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "PickedFileTests-\(UUID().uuidString)")
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    private func isThere(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func aCopyThatFitsIsReadAndDeletedOnceLetGo() throws {
        let url = try copy(bytes: 10)
        do {
            let file = PickedFile(copy: url)
            withExtendedLifetime(file) {
                #expect(file.measured(room: 10) == .fits(Data(repeating: 7, count: 10)))
                #expect(isThere(url), "there for as long as anything holds it")
            }
        }
        #expect(!isThere(url))
    }

    @Test func aCopyPastTheRoomIsTurnedAwayUnreadAndDeleted() throws {
        let url = try copy(bytes: 11)
        do {
            let file = PickedFile(copy: url)
            #expect(file.measured(room: 10) == .tooLarge)
        }
        #expect(!isThere(url))
    }

    @Test func aCopyNeverMeasuredIsDeletedAllTheSame() throws {
        let url = try copy(bytes: 10)
        do {
            _ = PickedFile(copy: url)
        }
        #expect(!isThere(url))
    }

    @Test func aCopyThatIsNotThereIsNeither() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "PickedFileTests-\(UUID().uuidString)")
        #expect(PickedFile(copy: missing).measured(room: 10) == nil)
    }
}

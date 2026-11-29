import Foundation
import Testing

@testable import MailStore

/// The app and its extensions each work out the signal's name from the path they opened the database by, and stop
/// hearing each other, with nothing failing, the day two of them arrive at different names for one file.
struct ChangeSignalNameTests {
    /// Known answers for 64-bit FNV-1a. A process can't check that another would hash as it does; it can check that
    /// it hashes as everyone does.
    @Test(arguments: [
        ("", 0xcbf2_9ce4_8422_2325), ("a", 0xaf63_dc4c_8601_ec8c), ("foobar", 0x8594_4171_f739_67e8),
    ])
    func theHashIsTheOneEveryProcessComputes(text: String, hash: UInt64) {
        #expect(ChangeSignal.Name.hash(text.utf8) == hash)
    }

    /// Written out, so a name that came to depend on the process, the platform or the run fails here.
    @Test func aPathHasOneNameWhereverAndWheneverItIsMade() {
        let name = ChangeSignal.Name(databaseAt: "/goodmail-no-such-directory/mail.sqlite")

        #expect(name.rawValue == "com.idanbirman.goodmail.store-changed.be896c2ebd545022")
    }

    @Test func filesInOneDirectoryAndInTwoHaveNamesOfTheirOwn() throws {
        let directory = try Self.directory()
        let other = try Self.directory()
        let name = ChangeSignal.Name(databaseAt: directory.appending(path: "mail.sqlite").path)

        #expect(name != ChangeSignal.Name(databaseAt: directory.appending(path: "other.sqlite").path))
        #expect(name != ChangeSignal.Name(databaseAt: other.appending(path: "mail.sqlite").path))
    }

    /// The file is there in one case and not yet in the other: a name is made from where the directory really is,
    /// so it can't change when the file appears.
    @Test(arguments: [true, false])
    func aFileReachedThroughASymbolicLinkHasTheNameOfItsRealPath(fileExists: Bool) throws {
        let real = try Self.directory()
        let link = real.deletingLastPathComponent().appending(path: "link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        if fileExists { try Data().write(to: real.appending(path: "mail.sqlite")) }

        let throughLink = ChangeSignal.Name(databaseAt: link.appending(path: "mail.sqlite").path)

        #expect(throughLink == ChangeSignal.Name(databaseAt: real.appending(path: "mail.sqlite").path))
    }

    #if canImport(Darwin)
        /// The two spellings iOS and macOS give for one place, which is how the app and an extension could come to
        /// disagree about the shared container. Nothing is made there: a name needs the directory, not the file.
        @Test func varAndPrivateVarAreOnePlace() {
            #expect(
                ChangeSignal.Name(databaseAt: "/var/tmp/goodmail-no-such-file.sqlite")
                    == ChangeSignal.Name(databaseAt: "/private/var/tmp/goodmail-no-such-file.sqlite")
            )
        }
    #endif

    /// The name's length is the base's and the hash's, whatever the path's.
    @Test func theNameIsAsShortForALongPath() {
        let deep = String(repeating: "/a-rather-long-folder-name", count: 200) + "/mail.sqlite"

        let name = ChangeSignal.Name(databaseAt: deep).rawValue

        #expect(name.hasPrefix("com.idanbirman.goodmail.store-changed."))
        #expect(name.utf8.count == 54)
    }

    private static func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ChangeSignalNameTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

import Foundation

extension ChangeSignal {
    /// What the `ChangeSignal`s on one database file share and those on any other file don't: on Darwin the name
    /// their notification is posted under, on Linux the key they are listed by. Both platforms make it here, so
    /// they have one idea of which paths are the same file.
    ///
    /// Each process makes it by itself from the path it opened the database by, so it has to come out the same
    /// in every one of them, or they stop hearing each other with nothing failing:
    ///
    /// - The path is made canonical first, because one place has more than one spelling: on iOS and macOS `/var`
    ///   is a symbolic link to `/private/var`, and the app and an extension needn't be handed the shared
    ///   container by the same one. It is the directory whose links are resolved, and the file's name is added
    ///   to it as spelled. So the name doesn't depend on whether the file exists yet, and `MailDatabase` has
    ///   made the directory before it makes a signal. A directory that isn't there resolves as far as it exists.
    ///   Nothing makes the database file itself a link, and two spellings that differ only in case are two names
    ///   even on a volume that holds them to be one file; every process spells the path from the same constants.
    /// - The hash is 64-bit FNV-1a over the path's UTF-8 bytes, written out here. Swift's `Hasher` is seeded
    ///   afresh in each process, and CryptoKit isn't in a Linux build. Two files whose paths hash alike would
    ///   only hear each other's writes and re-check for nothing, as every database did under the one name.
    ///
    /// The name is 54 bytes whatever the path's length.
    struct Name: Hashable, Sendable {
        static let base = "com.idanbirman.goodmail.store-changed"

        let rawValue: String

        init(databaseAt path: String) {
            let file = URL(filePath: path)
            let canonical = file.deletingLastPathComponent().resolvingSymlinksInPath()
                .appending(path: file.lastPathComponent).path
            let hash = String(Self.hash(canonical.utf8), radix: 16)
            rawValue = "\(Self.base).\(String(repeating: "0", count: 16 - hash.count))\(hash)"
        }

        static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
            bytes.reduce(0xcbf2_9ce4_8422_2325) { hash, byte in (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        }
    }
}

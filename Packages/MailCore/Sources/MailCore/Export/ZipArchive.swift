public import Foundation

/// Files saved as one `.zip`, stored without compression: what the reader shares when someone wants a conversation in
/// every format at once. Storing keeps it simple and loses little, since PDFs are compressed already and mail sources
/// are small. Names are UTF-8 and flagged as such, so a Hebrew subject survives the trip. No ZIP64: an archive that
/// would need it throws instead.
public enum ZipArchive {
    public struct Entry: Sendable {
        /// The file's name inside the archive. Unique within one archive.
        public let name: String
        public let data: Data

        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    public struct TooLarge: Error, Equatable {}

    /// The archive's bytes, every entry stamped with `modified` as the clock in `timeZone` reads it, since zip times
    /// carry no zone and unzippers show them as local. The all-ones counts, sizes and offsets are out too: readers take
    /// them to mean ZIP64.
    public static func data(for entries: [Entry], modified: Date, timeZone: TimeZone = .current) throws -> Data {
        guard entries.count < Int(UInt16.max) else { throw TooLarge() }
        let stamp = DOSTimestamp(modified, timeZone: timeZone)
        // Reserved up front: a conversation's sources and PDF can run to hundreds of megabytes, and growing the buffer
        // as it fills would briefly hold two copies.
        let names = entries.reduce(0) { $0 + $1.name.utf8.count }
        var archive = Data(capacity: entries.reduce(0) { $0 + $1.data.count } + 2 * names + 76 * entries.count + 22)
        var directory = Data(capacity: names + 46 * entries.count)
        for entry in entries {
            let name = Data(entry.name.utf8)
            guard let offset = UInt32(below: archive.count), let size = UInt32(below: entry.data.count),
                let nameLength = UInt16(exactly: name.count)
            else { throw TooLarge() }
            let fields = FileFields(
                stamp: stamp, crc: CRC32.checksum(entry.data), size: size, nameLength: nameLength)

            archive.append(le32: 0x0403_4b50)
            fields.write(to: &archive)
            archive.append(le16: 0)  // extra field length
            archive.append(name)
            archive.append(entry.data)

            directory.append(le32: 0x0201_4b50)
            directory.append(le16: versionNeeded)  // version made by: MS-DOS, 2.0
            fields.write(to: &directory)
            directory.append(le16: 0)  // extra field length
            directory.append(le16: 0)  // comment length
            directory.append(le16: 0)  // disk number
            directory.append(le16: 0)  // internal attributes
            directory.append(le32: 0)  // external attributes
            directory.append(le32: offset)
            directory.append(name)
        }
        guard let directoryOffset = UInt32(below: archive.count),
            let directorySize = UInt32(below: directory.count),
            UInt32(below: archive.count + directory.count) != nil
        else { throw TooLarge() }
        archive.append(directory)
        archive.append(le32: 0x0605_4b50)
        archive.append(le16: 0)  // this disk
        archive.append(le16: 0)  // disk where the directory starts
        archive.append(le16: UInt16(entries.count))
        archive.append(le16: UInt16(entries.count))
        archive.append(le32: directorySize)
        archive.append(le32: directoryOffset)
        archive.append(le16: 0)  // comment length
        return archive
    }

    /// 2.0: the lowest version that reads stored entries in folders, which every unzipper handles.
    private static let versionNeeded: UInt16 = 20

    /// The run of fields a local header and its directory record share, from "version needed" to "name length".
    private struct FileFields {
        let stamp: DOSTimestamp
        let crc: UInt32
        let size: UInt32
        let nameLength: UInt16

        func write(to data: inout Data) {
            data.append(le16: versionNeeded)
            data.append(le16: 1 << 11)  // flags: the name is UTF-8
            data.append(le16: 0)  // method: stored
            data.append(le16: stamp.time)
            data.append(le16: stamp.date)
            data.append(le32: crc)
            data.append(le32: size)  // compressed size
            data.append(le32: size)  // uncompressed size
            data.append(le16: nameLength)
        }
    }
}

/// A moment as MS-DOS wrote it, which zip headers still use: two-second steps, years from 1980 to 2107.
struct DOSTimestamp: Equatable {
    let date: UInt16
    let time: UInt16
}

extension DOSTimestamp {
    init(_ moment: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: moment)
        let year = min(max(parts.year ?? 1980, 1980), 2107) - 1980
        date = UInt16(year << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
    }
}

/// The CRC-32 zip, gzip and PNG use (polynomial 0xEDB88320, reflected).
enum CRC32 {
    static func checksum(_ data: Data) -> UInt32 {
        ~data.reduce(UInt32.max) { crc, byte in table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { crc, _ in crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
    }
}

extension UInt32 {
    /// The value when it fits short of all ones, which zip reserves to point at a ZIP64 record.
    fileprivate init?(below value: Int) {
        guard value >= 0, value < Int(UInt32.max) else { return nil }
        self.init(value)
    }
}

extension Data {
    fileprivate mutating func append(le16 value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    fileprivate mutating func append(le32 value: UInt32) {
        append(le16: UInt16(value & 0xFFFF))
        append(le16: UInt16(value >> 16))
    }
}

import Foundation
import Testing

@testable import MailCore

/// A conversation's files in one stored `.zip`, which Finder, Files, `unzip` and Claude open.
struct ZipArchiveTests {
    private let moment = Date(timeIntervalSince1970: 1_762_421_400)  // Thu Nov  6 09:30:00 2025 UTC

    @Test func everyEntryReadsBackFromTheCentralDirectoryWithItsNameAndBytes() throws {
        let entries: [ZipArchive.Entry] = [
            .init(name: "Plan.pdf", data: Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF])),
            .init(name: "Plan.eml", data: Data("Subject: Plan\r\n\r\nHi\r\n".utf8)),
            .init(name: "empty.txt", data: Data()),
        ]
        let archive = try ZipArchive.data(for: entries, modified: moment, timeZone: .gmt)
        let read = try ZipReader(archive)
        #expect(read.entries.map(\.name) == entries.map(\.name))
        #expect(read.entries.map(\.data) == entries.map(\.data))
    }

    @Test func eachEntryCarriesTheCRCOfItsBytes() throws {
        let data = Data("123456789".utf8)
        let archive = try ZipArchive.data(for: [.init(name: "check.txt", data: data)], modified: moment, timeZone: .gmt)
        #expect(try ZipReader(archive).entries.first?.crc == 0xCBF4_3926)
    }

    @Test func aHebrewNameIsStoredAsUTF8AndFlaggedSo() throws {
        let archive = try ZipArchive.data(
            for: [.init(name: "תוכנית.eml", data: Data("x".utf8))], modified: moment, timeZone: .gmt)
        let entry = try #require(try ZipReader(archive).entries.first)
        #expect(entry.name == "תוכנית.eml")
        #expect(entry.flags & (1 << 11) != 0)
    }

    @Test func entriesAreStampedWithTheMomentOnTheGivenClock() throws {
        let archive = try ZipArchive.data(for: [.init(name: "a", data: Data())], modified: moment, timeZone: .gmt)
        let stamp = try #require(try ZipReader(archive).entries.first?.stamp)
        #expect(stamp == DOSTimestamp(moment, timeZone: .gmt))
        #expect(stamp.date == UInt16(45 << 9 | 11 << 5 | 6))
        #expect(stamp.time == UInt16(9 << 11 | 30 << 5 | 0))
    }

    @Test func anEmptyArchiveIsJustTheEndRecord() throws {
        let archive = try ZipArchive.data(for: [], modified: moment)
        #expect(archive.count == 22)
        #expect(try ZipReader(archive).entries.isEmpty)
    }
}

/// Just enough of a zip reader to check what `ZipArchive` writes: the end record, then each central directory
/// record and the local header and bytes it points to, which must agree.
private struct ZipReader {
    struct Entry {
        let name: String
        let data: Data
        let crc: UInt32
        let flags: UInt16
        let stamp: DOSTimestamp
    }

    struct Malformed: Error {}

    let entries: [Entry]

    init(_ archive: Data) throws {
        let bytes = [UInt8](archive)
        func u16(_ at: Int) throws -> Int {
            guard at + 2 <= bytes.count else { throw Malformed() }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int { try u16(at) | u16(at + 2) << 16 }

        let end = bytes.count - 22
        guard end >= 0, try u32(end) == 0x0605_4b50 else { throw Malformed() }
        let count = try u16(end + 10)
        var record = try u32(end + 16)
        guard try u32(end + 12) == end - record else { throw Malformed() }
        var entries: [Entry] = []
        for _ in 0..<count {
            guard try u32(record) == 0x0201_4b50 else { throw Malformed() }
            let size = try u32(record + 20)
            let nameLength = try u16(record + 28)
            let local = try u32(record + 42)
            let name = Data(bytes[(record + 46)..<(record + 46 + nameLength)])
            guard try u32(local) == 0x0403_4b50, try u16(local + 8) == 0,
                Array(bytes[(local + 6)..<(local + 30)]) == Array(bytes[(record + 8)..<(record + 32)])
            else { throw Malformed() }
            let start = local + 30 + nameLength + (try u16(local + 28))
            entries.append(
                Entry(
                    name: String(decoding: name, as: UTF8.self), data: Data(bytes[start..<(start + size)]),
                    crc: UInt32(try u32(record + 16)), flags: UInt16(try u16(record + 8)),
                    stamp: DOSTimestamp(date: UInt16(try u16(record + 14)), time: UInt16(try u16(record + 12)))))
            record += 46 + nameLength + (try u16(record + 30)) + (try u16(record + 32))
        }
        self.entries = entries
    }
}

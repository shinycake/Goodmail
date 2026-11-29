import Foundation
import Testing

@testable import MailCore

/// Files sent inside another part: a `winmail.dat`'s, and those uuencoded into a message's text.
struct PackedFilesTests {
    private let report = Data("%PDF-1.4 report".utf8)
    private let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

    // MARK: winmail.dat

    @Test func aWinmailDatIsListedAsTheFilesInsideIt() throws {
        let stream = TNEFStream.message(files: [
            .init(title: "REPORT~1.PDF", longName: "Quarterly report.pdf", mimeType: "application/pdf", data: report),
            .init(title: "photo.jpg", data: photo),
        ])
        let message = mixed([body("See attached"), winmail(stream)])
        let files = message.content().attachments
        #expect(files.map(\.id) == ["2#1", "2#2"])
        #expect(files.map(\.filename) == ["Quarterly report.pdf", "photo.jpg"])
        #expect(files.map(\.mimeType) == ["application/pdf", "image/jpeg"])
        #expect(files.map(\.size) == [report.count, photo.count])
        #expect(files.allSatisfy { !$0.isInline && $0.fetchToken == "dat" })
        #expect(try #require(message.part(withID: "2#1")).data == report)
        #expect(try #require(message.part(withID: "2#2")).data == photo)
        #expect(message.part(withID: "2#3") == nil)
    }

    @Test func aFileWithNoNameIsNamedForItsPlace() {
        let stream = TNEFStream.message(files: [.init(data: report), .init(title: "  ", data: photo)])
        #expect(TNEF.files(in: stream).map(\.filename) == ["Attachment 1", "Attachment 2"])
    }

    @Test func aFileWhoseBytesComeOnlyAsAPropertyIsRead() {
        let stream = TNEFStream.message(files: [.init(longName: "notes.txt", dataAsProperty: Data("hi".utf8))])
        #expect(
            TNEF.files(in: stream) == [PackedFile(filename: "notes.txt", mimeType: "text/plain", data: Data("hi".utf8))]
        )
    }

    @Test func aStreamCutShortGivesTheFilesBeforeTheCut() throws {
        let whole = TNEFStream.message(files: [.init(title: "a.pdf", data: report), .init(title: "b.jpg", data: photo)])
        let cut = try #require(whole.range(of: photo)).lowerBound + 2
        #expect(TNEF.files(in: whole.prefix(cut)).map(\.filename) == ["a.pdf"])
    }

    @Test(arguments: [Data(), Data("not tnef at all".utf8), Data([0x78, 0x9F, 0x3E, 0x22])])
    func aWinmailDatThatHoldsNoFileStaysListed(stream: Data) {
        let files = mixed([body("Hi"), winmail(stream)]).content().attachments
        #expect(files.map(\.id) == ["2"])
        #expect(files.map(\.filename) == ["winmail.dat"])
    }

    @Test func aProviderThatListsFilesFirstUnpacksThemOnceFetched() {
        let stream = TNEFStream.message(files: [.init(title: "a.pdf", data: report)])
        let original = message(attachments: [
            MailCore.Attachment(
                id: "2", filename: "winmail.dat", mimeType: "application/ms-tnef", size: 99, fetchToken: "t1"),
            MailCore.Attachment(
                id: "3", filename: "winmail.dat", mimeType: "application/ms-tnef", size: 9, fetchToken: "t2"),
            MailCore.Attachment(id: "4", filename: "kept.zip", mimeType: "application/zip", size: 5, fetchToken: "t3"),
        ])
        #expect(original.tnefContainers.map(\.id) == ["2", "3"])
        let unpacked = original.unpackingTNEF(["2": stream, "3": Data("not tnef".utf8)])
        #expect(unpacked.attachments.map(\.id) == ["2#1", "3", "4"])
        #expect(unpacked.attachments.first?.fetchToken == "t1")
        #expect(PackedFiles.data(of: "2#1", inTNEF: stream) == report)
    }

    @Test func aPackedFileIsKeptOnDiskUnderItsOwnName() async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = AttachmentFiles(root: root)
        let id = Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m")
        let packed = MailCore.Attachment(id: "2#1", filename: "a.pdf", mimeType: "application/pdf", size: report.count)
        let url = try await files.keep(report, for: packed, in: id)
        #expect(url.lastPathComponent == "a.pdf")
        #expect(await files.cachedData(for: packed, in: id) == report)
        let container = MailCore.Attachment(id: "2", filename: "a.pdf", mimeType: "application/pdf", size: 1)
        #expect(await files.cachedData(for: container, in: id) == nil)
    }

    @Test func anOutlookItemAttachedWholeIsNotAFileOfItsOwn() {
        let item = TNEFStream.message(files: [.init(title: "inner.pdf", data: report)])
        let stream = TNEFStream.message(files: [
            .init(longName: "Meeting", dataAsProperty: item), .init(title: "a.pdf", data: report),
        ])
        #expect(TNEF.files(in: stream).map(\.filename) == ["a.pdf"])
    }

    @Test(arguments: [0xFFFF_FFFF, 0x8000_0000, 0x1000_0000])
    func aStreamThatClaimsTooMuchIsReadNoFurther(claim: Int) {
        let le32 = (0..<4).map { UInt8(claim >> ($0 * 8) & 0xFF) }
        // A property count, then a multi-valued 16-byte property with the count, then a text one with it.
        let properties = le32 + [0x48, 0x10, 0x00, 0x30] + le32 + [0x1E, 0x00, 0x07, 0x37] + le32
        var bytes: [UInt8] = [0x78, 0x9F, 0x3E, 0x22, 0x01, 0x00]
        bytes += [2, 0x02, 0x90, 0x06, 0x00, 0, 0, 0, 0, 0, 0]
        bytes += [2, 0x05, 0x90, 0x06, 0x00] + (0..<4).map { UInt8(properties.count >> ($0 * 8) & 0xFF) }
        bytes += properties + [0, 0]
        bytes += [2, 0x0F, 0x80, 0x06, 0x00] + le32 + [1, 2, 3]
        #expect(TNEF.files(in: Data(bytes)).isEmpty)
    }

    // MARK: uuencode

    @Test func aFileUuencodedIntoTheTextIsListedAndLeavesTheText() throws {
        let text = "Here it is:\n\n\(UUStream.encoded(report, name: "report.pdf"))\n\nThanks"
        let message = mixed([body(text)])
        let content = message.content()
        #expect(content.body.plain == "Here it is:\n\n\nThanks")
        #expect(content.attachments.map(\.id) == ["1#1"])
        #expect(content.attachments.map(\.filename) == ["report.pdf"])
        #expect(content.attachments.map(\.mimeType) == ["application/pdf"])
        #expect(try #require(message.part(withID: "1#1")).data == report)
    }

    @Test(arguments: [1, 2, 3, 44, 45, 46, 200])
    func uuencodeRoundTripsEveryLength(count: Int) {
        let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 37) })
        let split = UUEncoded.split(UUStream.encoded(data, name: "x.bin"))
        #expect(split.files == [PackedFile(filename: "x.bin", mimeType: nil, data: data)])
        #expect(split.text.isEmpty)
    }

    @Test func uuencodeWithSpacesForZerosIsRead() {
        // Three zero bytes, with the spaces that end the line lost on the way, as relays trim them.
        #expect(
            UUEncoded.split("begin 644 /home/u/z.bin\n#\n \nend").files
                == [PackedFile(filename: "z.bin", mimeType: nil, data: Data([0, 0, 0]))])
    }

    @Test func aBase64BeginIsRead() {
        let text = "begin-base64 644 photo.jpg\n\(photo.base64EncodedString())\n====\n"
        #expect(UUEncoded.split(text).files == [PackedFile(filename: "photo.jpg", mimeType: nil, data: photo)])
    }

    @Test(arguments: [
        "begin 644 a.txt\n#0V%T\n",  // never ends
        "begin 644 a.txt\nnot uuencode at all ~~~~ {}\nend\n",
        "Let's begin 644 again\nend",
        "begin the meeting\nend",
        "To make it private:\nbegin 644 x\n\nend",  // a tutorial, not a file
    ])
    func textThatOnlyLooksLikeAFileIsKept(text: String) {
        let split = UUEncoded.split(text)
        #expect(split.files.isEmpty)
        #expect(split.text == text)
    }

    @Test func aFileWrittenAsAFileIsNotSplit() {
        let part = MIMEPart(
            partID: "2", mimeType: "text/plain",
            headers: [("Content-Disposition", "attachment; filename=log.txt")], filename: "log.txt",
            data: Data(UUStream.encoded(report, name: "r.pdf").utf8))
        #expect(mixed([body("Hi"), part]).content().attachments.map(\.id) == ["2"])
    }

    // MARK: Helpers

    private func body(_ text: String) -> MIMEPart {
        MIMEPart(partID: "1", mimeType: "text/plain", data: Data(text.utf8))
    }

    private func winmail(_ stream: Data) -> MIMEPart {
        MIMEPart(
            partID: "2", mimeType: "application/ms-tnef", filename: "winmail.dat", data: stream, size: stream.count,
            fetchToken: "dat")
    }

    private func mixed(_ parts: [MIMEPart]) -> MIMEPart {
        MIMEPart(partID: "", mimeType: "multipart/mixed", parts: parts)
    }

    private func message(attachments: [MailCore.Attachment]) -> Message {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            from: Contact(name: nil, address: "a@example.com"), subject: "Files", date: .distantPast,
            body: MessageBody(plain: "Hi"), attachments: attachments)
    }
}

/// Writes TNEF streams as Exchange does, for the reader to take apart.
private enum TNEFStream {
    struct File {
        var title: String?
        var longName: String?
        var mimeType: String?
        var data: Data?
        var dataAsProperty: Data?
    }

    static func message(files: [File]) -> Data {
        var bytes: [UInt8] = [0x78, 0x9F, 0x3E, 0x22, 0x01, 0x00]
        bytes += attribute(level: 1, id: 0x0008_9006, value: [0x00, 0x00, 0x01, 0x00])  // attTnefVersion
        bytes += attribute(level: 1, id: 0x0001_8004, value: Array("Subject\0".utf8))  // a message attribute
        for file in files {
            bytes += attribute(level: 2, id: 0x0006_9002, value: Array(repeating: 0, count: 14))
            if let title = file.title { bytes += attribute(level: 2, id: 0x0001_8010, value: Array("\(title)\0".utf8)) }
            if let data = file.data { bytes += attribute(level: 2, id: 0x0006_800F, value: Array(data)) }
            bytes += attribute(level: 2, id: 0x0006_9005, value: properties(of: file))
        }
        return Data(bytes)
    }

    private static func attribute(level: UInt8, id: UInt32, value: [UInt8]) -> [UInt8] {
        let checksum = value.reduce(0) { ($0 + Int($1)) & 0xFFFF }
        return [level] + le32(Int(id)) + le32(value.count) + value + le16(checksum)
    }

    private static func properties(of file: File) -> [UInt8] {
        var properties: [[UInt8]] = []
        // A number and a named property first, which the reader must step over.
        properties.append(le16(0x0003) + le16(0x0E20) + le32(1234))
        properties.append(le16(0x0003) + le16(0x8001) + Array(repeating: 7, count: 16) + le32(0) + le32(42) + le32(9))
        if let longName = file.longName {
            let utf16: [UInt8] = longName.utf16.flatMap { le16(Int($0)) } + [0, 0]
            properties.append(le16(0x001F) + le16(0x3707) + le32(1) + le32(utf16.count) + padded(utf16))
        }
        if let mimeType = file.mimeType {
            let ascii = Array("\(mimeType)\0".utf8)
            properties.append(le16(0x001E) + le16(0x370E) + le32(1) + le32(ascii.count) + padded(ascii))
        }
        if let data = file.dataAsProperty {
            let object = Array(repeating: 0xAB, count: 16) + Array(data)
            properties.append(le16(0x000D) + le16(0x3701) + le32(1) + le32(object.count) + padded(object))
        }
        return le32(properties.count) + properties.flatMap { $0 }
    }

    private static func padded(_ bytes: [UInt8]) -> [UInt8] {
        bytes + Array(repeating: 0, count: (4 - bytes.count % 4) % 4)
    }

    private static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
    private static func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(value >> ($0 * 8) & 0xFF) } }
}

/// Writes uuencode as `uuencode(1)` does, with a backquote for a zero.
private enum UUStream {
    static func encoded(_ data: Data, name: String) -> String {
        let bytes = Array(data)
        var lines = ["begin 644 \(name)"]
        for start in stride(from: 0, to: bytes.count, by: 45) {
            let chunk = Array(bytes[start..<min(start + 45, bytes.count)])
            var line = [character(chunk.count)]
            for group in stride(from: 0, to: chunk.count, by: 3) {
                let three = (0..<3).map { group + $0 < chunk.count ? Int(chunk[group + $0]) : 0 }
                line += [
                    three[0] >> 2, (three[0] & 3) << 4 | three[1] >> 4, (three[1] & 15) << 2 | three[2] >> 6,
                    three[2] & 63,
                ].map(character)
            }
            lines.append(String(line))
        }
        return (lines + ["`", "end"]).joined(separator: "\n")
    }

    private static func character(_ value: Int) -> Character {
        Character(Unicode.Scalar(UInt8(value == 0 ? 96 : value + 32)))
    }
}

import Foundation

/// The files inside a `winmail.dat`: Outlook's Transport Neutral Encapsulation Format, which Exchange sends in place
/// of a message's attachments when it thinks the recipient runs Outlook too ([MS-OXTNEF]). Only the files are read;
/// the message's body is in its other parts, as Exchange sends it.
enum TNEF {
    /// The four bytes every TNEF stream starts with, little-endian 0x223E9F78.
    private static let signature: [UInt8] = [0x78, 0x9F, 0x3E, 0x22]

    /// Whether `data` is a TNEF stream.
    static func isTNEF(_ data: Data) -> Bool { data.starts(with: signature) }

    /// Whether a part is sent as a TNEF stream, by its type or Outlook's name for it.
    static func isContainer(mimeType: String, filename: String) -> Bool {
        ["application/ms-tnef", "application/vnd.ms-tnef"].contains(mimeType.lowercased())
            || filename.caseInsensitiveCompare("winmail.dat") == .orderedSame
    }

    /// The files `data` carries, in order. A stream cut short or written wrong gives the files read before the
    /// fault; one that isn't TNEF, or holds no file, gives none.
    static func files(in data: Data) -> [PackedFile] {
        guard isTNEF(data) else { return [] }
        var reader = Reader(bytes: Array(data))
        reader.offset = 6  // the signature, then a two-byte key nothing uses
        var files: [PartialFile] = []
        while let attribute = reader.attribute() {
            // A file's attributes are at the attachment level and start with its rendering data.
            guard attribute.level == 2 else { continue }
            switch attribute.name {
            case 0x9002: files.append(PartialFile())
            case 0x8010 where !files.isEmpty: files[files.count - 1].title = Self.string8(attribute.value)
            case 0x800F where !files.isEmpty: files[files.count - 1].data = Data(attribute.value)
            case 0x9005 where !files.isEmpty: files[files.count - 1].read(properties: attribute.value)
            default: break
            }
        }
        return files.enumerated().compactMap { index, file in file.packed(number: index + 1) }
    }

    /// One file as its attributes come in.
    private struct PartialFile {
        var title: String?
        var longName: String?
        /// The 8.3 name, or the name Outlook shows, for a file with no long name.
        var shortName: String?
        var displayName: String?
        var mimeType: String?
        var data: Data?

        /// The file's MAPI properties: its long name and type, and its bytes when no attribute carried them.
        mutating func read(properties: ArraySlice<UInt8>) {
            for (id, value) in MAPIProperties.read(properties) {
                switch (id, value) {
                case (0x3707, .text(let name)): longName = name
                case (0x3704, .text(let name)): shortName = name
                case (0x3001, .text(let name)): displayName = name
                case (0x370E, .text(let type)): mimeType = type
                case (0x3701, .bytes(let bytes)) where data == nil: data = Data(bytes)
                default: break
                }
            }
        }

        /// The file, unless it has no bytes, or is an Outlook item attached whole, which only Outlook opens: its
        /// bytes are a TNEF stream of their own.
        func packed(number: Int) -> PackedFile? {
            guard let data, !TNEF.isTNEF(data) else { return nil }
            let name =
                [longName, shortName, title, displayName].lazy.compactMap { $0?.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? "Attachment \(number)"
            return PackedFile(filename: name, mimeType: mimeType, data: data)
        }
    }

    /// An 8-bit string that ends at its first zero byte, in the sender's Windows code page, which TNEF doesn't
    /// name; Windows-1252 reads the names Western mail gives its files.
    static func string8(_ bytes: ArraySlice<UInt8>) -> String {
        let text = bytes.prefix { $0 != 0 }
        return String(data: Data(text), encoding: .windowsCP1252) ?? String(decoding: text, as: UTF8.self)
    }

    /// Reads TNEF's little-endian fields, never past the end.
    struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count >= 0, count <= bytes.count - offset else { return nil }
            defer { offset += count }
            return bytes[offset..<offset + count]
        }

        mutating func uint16() -> Int? { take(2).map { Int($0[$0.startIndex]) | Int($0[$0.startIndex + 1]) << 8 } }

        /// `nil` past the end, and for a value too large for `Int`, as any over 2 GB is on a 32-bit watch.
        mutating func uint32() -> Int? {
            take(4).flatMap { bytes in Int(exactly: bytes.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }) }
        }

        var remaining: Int { bytes.count - offset }

        /// The next attribute: its level, the low half of its ID, which names it, and its value. Its checksum is
        /// skipped, not checked: a file whose bytes are off is still better shown than lost.
        mutating func attribute() -> (level: UInt8, name: Int, value: ArraySlice<UInt8>)? {
            guard let level = take(1)?.first, let id = uint32(), let length = uint32(), let value = take(length),
                take(2) != nil
            else { return nil }
            return (level, id & 0xFFFF, value)
        }

        /// Skips to the next multiple of four, where MAPI pads each value to.
        mutating func align() {
            offset = min(bytes.count, (offset + 3) & ~3)
        }
    }
}

/// The MAPI properties an attribute such as `attAttachment` holds ([MS-OXTNEF] §2.1.3.4). Only text and byte values
/// are kept; the others are read past.
enum MAPIProperties {
    enum Value {
        case text(String)
        case bytes(ArraySlice<UInt8>)
    }

    /// Each property's ID and value, in order, up to the first one whose type isn't known.
    static func read(_ bytes: ArraySlice<UInt8>) -> [(id: Int, value: Value)] {
        var reader = TNEF.Reader(bytes: Array(bytes))
        guard let count = reader.uint32() else { return [] }
        var properties: [(id: Int, value: Value)] = []
        for _ in 0..<min(count, 10_000) {
            guard let type = reader.uint16(), let id = reader.uint16() else { break }
            // A named property says whose it is and its name or number first.
            if id >= 0x8000 {
                guard reader.take(16) != nil, let kind = reader.uint32() else { break }
                if kind == 0 {
                    guard reader.uint32() != nil else { break }
                } else {
                    guard let length = reader.uint32(), reader.take(length) != nil else { break }
                    reader.align()
                }
            }
            let isMultiple = type & 0x1000 != 0
            guard let values = values(of: type & 0x0FFF, multiple: isMultiple, from: &reader) else { break }
            if !isMultiple, let value = values.first { properties.append((id, value)) }
        }
        return properties
    }

    /// The values of one property, or `nil` when its type isn't known, after which nothing can be read.
    private static func values(of type: Int, multiple: Bool, from reader: inout TNEF.Reader) -> [Value]? {
        let fixedSizes = [
            0x0001: 4, 0x0002: 4, 0x0003: 4, 0x0004: 4, 0x000A: 4, 0x000B: 4, 0x0005: 8, 0x0006: 8,
            0x0007: 8, 0x0014: 8, 0x0040: 8, 0x0048: 16,
        ]
        if let size = fixedSizes[type] {
            let count = multiple ? reader.uint32() : 1
            guard let count, count <= reader.remaining / size, reader.take(size * count) != nil else { return nil }
            return []
        }
        guard [0x001E, 0x001F, 0x0102, 0x000D].contains(type), let count = reader.uint32(), (0..<10_000).contains(count)
        else {
            return nil
        }
        var values: [Value] = []
        for _ in 0..<count {
            guard let length = reader.uint32(), let bytes = reader.take(length) else { return nil }
            reader.align()
            switch type {
            case 0x001E: values.append(.text(TNEF.string8(bytes)))
            case 0x001F:
                var units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map {
                    UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
                }
                if let end = units.firstIndex(of: 0) { units.removeSubrange(end...) }
                values.append(.text(String(decoding: units, as: UTF16.self)))
            case 0x000D:
                // An object starts with the 16-byte ID of its interface.
                values.append(.bytes(bytes.dropFirst(16)))
            default: values.append(.bytes(bytes))
            }
        }
        return values
    }
}

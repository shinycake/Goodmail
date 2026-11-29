import Foundation

/// Files written into a message's text, as mail from before MIME, and some tools still, sends them: a `begin` line
/// naming the file, its bytes uuencoded (or, from `begin-base64`, in base64), then an `end` line.
enum UUEncoded {
    /// `text` without the files written into it, and those files, in order. A file whose `end` never comes, or
    /// whose lines aren't uuencode, is left in the text as it was.
    static func split(_ text: String) -> (text: String, files: [PackedFile]) {
        guard text.contains("begin") else { return (text, []) }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var kept: [Substring] = []
        var files: [PackedFile] = []
        var index = lines.startIndex
        while index < lines.endIndex {
            if let start = Start(lines[index]), let (file, end) = read(start, lines[(index + 1)...]) {
                files.append(file)
                index = end + 1
            } else {
                kept.append(lines[index])
                index += 1
            }
        }
        guard !files.isEmpty else { return (text, []) }
        return (kept.joined(separator: "\n").trimmingCharacters(in: .newlines), files)
    }

    /// A `begin` line: `begin 644 report.pdf`, or `begin-base64 644 report.pdf`.
    private struct Start {
        let isBase64: Bool
        let filename: String

        init?(_ line: Substring) {
            guard let match = line.wholeMatch(of: /begin(-base64)? +[0-7]{3,4} +(.+?)[ \t]*/) else { return nil }
            isBase64 = match.output.1 != nil
            // Some encoders write the path the file came from.
            filename = String(match.output.2.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? match.output.2)
        }
    }

    /// The file a `begin` line starts, and the index of its `end` line.
    private static func read(_ start: Start, _ lines: ArraySlice<Substring>) -> (PackedFile, Int)? {
        var data = Data()
        for index in lines.indices {
            // A space is a zero in uuencode, so only the end of a line that isn't one is trimmed.
            let line = String(lines[index])
            let word = line.trimmingCharacters(in: .whitespaces)
            if start.isBase64 {
                if word == "====" { return data.isEmpty ? nil : (file(start, data), index) }
                guard let bytes = Data(base64Encoded: word) else { return nil }
                data += bytes
            } else {
                if word == "end" { return data.isEmpty ? nil : (file(start, data), index) }
                guard let bytes = decoded(line) else { return nil }
                data += bytes
            }
        }
        return nil
    }

    private static func file(_ start: Start, _ data: Data) -> PackedFile {
        PackedFile(filename: start.filename, mimeType: nil, data: data)
    }

    /// One uuencoded line: its first character says how many bytes it holds, and every four characters after it
    /// hold three. A backquote stands for a space, as many encoders write it. `nil` for a line that isn't one.
    static func decoded(_ line: String) -> Data? {
        let values = line.utf8.map { Int($0) - 32 }
        guard let count = values.first.map({ $0 & 63 }), values.allSatisfy({ (0...64).contains($0) }) else {
            return line.isEmpty ? Data() : nil
        }
        // A line short of its count lost the spaces it ended with on the way, and spaces are zeros.
        let sextets = values.dropFirst().map { $0 & 63 }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        var groups = sextets[...]
        while bytes.count < count {
            let group = Array(groups.prefix(4)) + Array(repeating: 0, count: max(0, 4 - groups.prefix(4).count))
            groups = groups.dropFirst(4)
            let three = [
                group[0] << 2 | group[1] >> 4, (group[1] & 15) << 4 | group[2] >> 2, (group[2] & 3) << 6 | group[3],
            ]
            bytes += three.prefix(count - bytes.count).map { UInt8($0 & 0xFF) }
        }
        return Data(bytes)
    }
}

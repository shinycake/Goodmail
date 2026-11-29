import Foundation

/// Base64 read the way a mail reader has to (RFC 2045 §6.8): whatever isn't in its alphabet is skipped, as its line
/// breaks are; padding ends a group wherever it falls, as where a sender joined pieces it encoded apart; and text cut
/// short, as the start of a message fetched for a snippet is, gives the bytes it holds.
enum LenientBase64 {
    static func decode(_ text: some Sequence<UInt8>) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.underestimatedCount / 4 * 3)
        var group: UInt32 = 0
        var count = 0
        /// A group cut short holds a byte for two characters and two for three; one character holds none.
        func endGroup() {
            if count >= 2 { bytes.append(UInt8(truncatingIfNeeded: group >> (count == 2 ? 4 : 10))) }
            if count == 3 { bytes.append(UInt8(truncatingIfNeeded: group >> 2)) }
            group = 0
            count = 0
        }
        for character in text {
            if character == UInt8(ascii: "=") {
                endGroup()
                continue
            }
            let value = values[Int(character)]
            guard value != notInAlphabet else { continue }
            group = group << 6 | UInt32(value)
            count += 1
            if count == 4 {
                bytes.append(UInt8(truncatingIfNeeded: group >> 16))
                bytes.append(UInt8(truncatingIfNeeded: group >> 8))
                bytes.append(UInt8(truncatingIfNeeded: group))
                group = 0
                count = 0
            }
        }
        endGroup()
        return Data(bytes)
    }

    private static let notInAlphabet: UInt8 = 0xFF

    /// Each byte's six bits, or `notInAlphabet`.
    private static let values: [UInt8] = {
        var values = [UInt8](repeating: notInAlphabet, count: 256)
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        for (value, character) in alphabet.utf8.enumerated() { values[Int(character)] = UInt8(value) }
        return values
    }()
}

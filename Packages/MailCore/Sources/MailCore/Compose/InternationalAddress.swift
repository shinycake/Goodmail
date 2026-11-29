import Foundation

/// An address as it travels between servers. Its domain goes in ASCII (IDNA, RFC 5891): each label that isn't ASCII
/// as `xn--` and its Punycode (RFC 3492), which every server reads. Its local part is the recipient's own and goes
/// as written; one that isn't ASCII needs servers that take UTF-8 (RFC 6531, RFC 6532), which most large ones do.
enum InternationalAddress {
    /// `address` with its domain in ASCII. An address with no `@`, or a domain label Punycode can't hold, is left
    /// as it is, for the server to refuse.
    static func ascii(_ address: String) -> String {
        guard let at = address.lastIndex(of: "@") else { return address }
        let domain = address[address.index(after: at)...]
        guard !domain.unicodeScalars.allSatisfy(\.isASCII) else { return address }
        // UTS 46 maps a domain before it is encoded: one letter, one way (NFKC, so full-width `ｇｍａｉｌ` is `gmail`),
        // in lower case, and the full stops other scripts write as dots.
        let mapped = domain.precomposedStringWithCompatibilityMapping.lowercased()
            .replacing(/[\u{3002}\u{FF0E}\u{FF61}]/, with: ".")
        var labels: [String] = []
        for label in mapped.split(separator: ".", omittingEmptySubsequences: false) {
            guard !label.unicodeScalars.allSatisfy(\.isASCII) else {
                labels.append(String(label))
                continue
            }
            guard let encoded = Punycode.encoded(String(label)) else { return address }
            labels.append("xn--" + encoded)
        }
        return address[...at] + labels.joined(separator: ".")
    }
}

/// RFC 3492's Bootstring with Punycode's parameters, which writes any Unicode label in letters, digits and hyphens.
enum Punycode {
    private static let base = 36
    private static let tMin = 1
    private static let tMax = 26

    /// `label` in Punycode, without the `xn--` before it; `nil` for one too long to count, which no domain is.
    static func encoded(_ label: String) -> String? {
        let scalars = label.unicodeScalars.map { Int($0.value) }
        let basic = scalars.filter { $0 < 0x80 }
        var output = String(String.UnicodeScalarView(basic.compactMap(Unicode.Scalar.init)))
        if !basic.isEmpty { output.append("-") }
        var codePoint = 0x80
        var delta = 0
        var bias = 72
        var handled = basic.count
        while handled < scalars.count {
            guard let next = scalars.filter({ $0 >= codePoint }).min() else { return nil }
            let (step, overflow) = (next - codePoint).multipliedReportingOverflow(by: handled + 1)
            guard !overflow, delta <= Int(Int32.max) - step else { return nil }
            delta += step
            codePoint = next
            for scalar in scalars {
                if scalar < codePoint { delta += 1 }
                guard scalar == codePoint else { continue }
                var remainder = delta
                var k = base
                while true {
                    let threshold = k <= bias ? tMin : k >= bias + tMax ? tMax : k - bias
                    if remainder < threshold { break }
                    output.append(digit(threshold + (remainder - threshold) % (base - threshold)))
                    remainder = (remainder - threshold) / (base - threshold)
                    k += base
                }
                output.append(digit(remainder))
                bias = adapted(delta, points: handled + 1, isFirst: handled == basic.count)
                delta = 0
                handled += 1
            }
            delta += 1
            codePoint += 1
        }
        return output
    }

    private static func digit(_ value: Int) -> Character {
        Character(Unicode.Scalar(UInt8(value < 26 ? 0x61 + value : 0x30 + value - 26)))
    }

    private static func adapted(_ delta: Int, points: Int, isFirst: Bool) -> Int {
        var delta = isFirst ? delta / 700 : delta / 2
        delta += delta / points
        var k = 0
        while delta > (base - tMin) * tMax / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + 38)
    }
}

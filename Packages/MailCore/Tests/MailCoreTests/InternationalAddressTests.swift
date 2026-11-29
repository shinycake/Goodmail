import Foundation
import Testing

@testable import MailCore

/// Addresses outside English go between servers with their domains in ASCII, and their own names as written.
struct InternationalAddressTests {
    @Test(arguments: [
        ("bücher", "bcher-kva"), ("münchen", "mnchen-3ya"), ("日本語", "wgv71a119e"),
        ("ドメイン名例", "eckwd4c7cu47r2wf"), ("דוגמה", "6dbbec0c"), ("пример", "e1afmkfd"), ("δοκιμή", "jxalpdlp"),
        ("faß", "fa-hia"),
    ])
    func punycodeWritesWhatRFC3492Writes(label: String, encoded: String) {
        #expect(Punycode.encoded(label) == encoded)
    }

    @Test(arguments: [
        ("anna@bücher.de", "anna@xn--bcher-kva.de"),
        ("Anna@BÜCHER.de", "Anna@xn--bcher-kva.de"),
        ("info@例え。日本語", "info@xn--r8jz45g.xn--wgv71a119e"),
        ("dana@דוגמה.ישראל", "dana@xn--6dbbec0c.xn--4dbrk0ce"),
        ("דנה@דוגמה.ישראל", "דנה@xn--6dbbec0c.xn--4dbrk0ce"),
        ("dana@example.com", "dana@example.com"),
        ("a@ｇｍａｉｌ．ｃｏｍ", "a@gmail.com"),
        ("no-at-sign", "no-at-sign"),
    ])
    func anAddressTravelsWithItsDomainInASCII(address: String, travels: String) {
        #expect(InternationalAddress.ascii(address) == travels)
    }

    @Test func aMessageNamesItsRecipientsAsServersRead() {
        let header = MIMEWriter.header(
            "To",
            [
                MIMEWriter.mailbox(Contact(name: "Anna", address: "anna@bücher.de")),
                MIMEWriter.mailbox(Contact(name: nil, address: "דנה@דוגמה.ישראל")),
            ])
        #expect(header == "To: Anna <anna@xn--bcher-kva.de>, דנה@xn--6dbbec0c.xn--4dbrk0ce")
    }
}

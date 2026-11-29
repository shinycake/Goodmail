import Foundation
import Testing

@testable import MailCore

struct EncodedWordsTests {
    @Test func encodedWordsDecodeAndJoinAcrossFolding() {
        #expect(EncodedWords.decode("=?UTF-8?B?16nXnNeV150=?= =?utf-8?b?16LXldec150=?=") == "שלוםעולם")
        #expect(EncodedWords.decode("Re: =?iso-8859-1?q?caf=E9_cr=E8me?= now") == "Re: café crème now")
        #expect(EncodedWords.decode("Plain = text?") == "Plain = text?")
    }

    /// Senders cut long text into words by bytes, so a character's bytes can fall in two words.
    @Test(arguments: [
        "=?UTF-8?B?16nXnNeV?= =?UTF-8?B?150=?=", "=?UTF-8?Q?=D7=A9=D7=9C=D7?=\r\n =?utf-8?q?=95=D7=9D?=",
        "=?UTF-8?B?16nXnA==?= =?UTF-8?Q?=D7=95=D7=9D?=",
    ])
    func aCharacterSplitBetweenWordsIsWhole(header: String) {
        #expect(EncodedWords.decode(header) == "שלום")
    }

    /// Each Japanese word shifts into its letters and back out, so the words are read one by one.
    @Test func wordsInACharsetThatShiftsAreEachReadWhole() {
        #expect(
            EncodedWords.decode("=?ISO-2022-JP?B?GyRCJDMkcyRLJEEkTxsoQg==?=\r\n =?ISO-2022-JP?B?GyRCQCQzJhsoQg==?=")
                == "こんにちは世界")
    }

    @Test func aQuoteThatNeverClosesStillHasItsWordsDecoded() {
        #expect(
            EncodedWords.decodeAddresses("\"Dana =?UTF-8?B?16nXnNeV150=?= <dana@example.com>")
                == "\"Dana שלום <dana@example.com>")
    }

    @Test func wordsInDifferentCharsetsAreReadApart() {
        #expect(EncodedWords.decode("=?iso-8859-1?Q?caf=E9?= =?UTF-8?B?16nXnA==?= end") == "caféשל end")
    }

    @Test func whatSendersGetWrongStillReads() {
        #expect(EncodedWords.decode("=?UTF-8?Q?Hello World?=") == "Hello World", "a space inside a word")
        #expect(EncodedWords.decode("=?UTF-8?Q?100%_=_all?=") == "100% = all", "an equals sign that escapes nothing")
        #expect(EncodedWords.decode("=?UTF-8*en?B?aGk=?=") == "hi", "a language after the charset")
        #expect(EncodedWords.decode("=?UTF-8?B?aGk?=") == "hi", "no padding")
    }

    @Test func aNameWithAMarkOfTheListStaysOneName() {
        let header =
            "=?UTF-8?Q?Levi=2C_Dana?= <dana@x.com>, \"=?UTF-8?B?16nXnNeV150=?=\" <s@x.com>, "
            + "=?UTF-8?Q?a=22b?= =?UTF-8?Q?=3Cc=3E?= Levi <l@x.com>, d@x.com (=?UTF-8?Q?caf=C3=A9?=)"
        #expect(
            Contact.list(parsing: EncodedWords.decodeAddresses(header)) == [
                Contact(name: "Levi, Dana", address: "dana@x.com"), Contact(name: "שלום", address: "s@x.com"),
                Contact(name: "a\"b<c> Levi", address: "l@x.com"), Contact(name: "café", address: "d@x.com"),
            ])
    }

    @Test func anAddressHeaderWithoutEncodedWordsIsUntouched() {
        let header = #""Levi, Dana" <dana@x.com>, b@x.com"#
        #expect(EncodedWords.decodeAddresses(header) == header)
    }
}

struct LenientBase64Tests {
    @Test(arguments: [
        ("", ""), ("aA", "h"), ("aGk", "hi"), ("aGk=", "hi"), ("aGk=aGk=", "hihi"), ("a", ""), ("a G\nk", "hi"),
    ])
    func readsWhatItCan(encoded: String, text: String) {
        #expect(LenientBase64.decode(encoded.utf8) == Data(text.utf8))
    }

    @Test func agreesWithFoundationOnWholeText() {
        let data = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        #expect(LenientBase64.decode(data.base64EncodedString(options: .lineLength76Characters).utf8) == data)
    }
}

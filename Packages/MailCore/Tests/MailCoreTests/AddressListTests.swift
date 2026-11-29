import Foundation
import Testing

@testable import MailCore

/// Address lists as headers and writers spell them.
struct AddressListTests {
    private func contact(_ name: String?, _ address: String) -> Contact { Contact(name: name, address: address) }

    @Test func aListSplitsOnlyAtCommasOutsideQuotesCommentsAndBrackets() {
        #expect(Contact.list(parsing: "a@x.com, b@x.com") == [contact(nil, "a@x.com"), contact(nil, "b@x.com")])
        #expect(
            Contact.list(parsing: #""Levi, Dana" <dana@x.com>, b@x.com"#) == [
                contact("Levi, Dana", "dana@x.com"), contact(nil, "b@x.com"),
            ])
        #expect(
            Contact.list(parsing: "Dana <dana,levi@x.com>, b@x.com") == [
                contact("Dana", "dana,levi@x.com"), contact(nil, "b@x.com"),
            ])
        // A quote inside angle brackets hides a closing bracket and a comma from the scan, until it closes.
        #expect(
            Contact.list(parsing: #"<"a>,b"@x.com>, "Levi, Dana" <dana@x.com>,"#) == [
                contact(nil, #""a>,b"@x.com"#), contact("Levi, Dana", "dana@x.com"),
            ])
        // Angle brackets inside quotes are text: the comma after the quote still splits.
        #expect(
            Contact.list(parsing: #""<Dana" a@x.com, b@x.com"#) == [
                contact(nil, #""<Dana" a@x.com"#), contact(nil, "b@x.com"),
            ])
        #expect(
            Contact.list(parsing: "dana@x.com (Levi, Dana), b@x.com") == [
                contact("Levi, Dana", "dana@x.com"), contact(nil, "b@x.com"),
            ])
        #expect(Contact.list(parsing: "a@x.com,") == [contact(nil, "a@x.com")])
        #expect(Contact.list(parsing: "").isEmpty)
    }

    @Test func aNameIsItsWordsWithoutTheirQuoting() {
        #expect(Contact(parsing: #""Dana \"DL\" Levi" <dana@x.com>"#) == contact(#"Dana "DL" Levi"#, "dana@x.com"))
        #expect(Contact(parsing: #""Dana" Levi <dana@x.com>"#) == contact("Dana Levi", "dana@x.com"))
        #expect(Contact(parsing: "Dana Levi (work) <dana@x.com>") == contact("Dana Levi", "dana@x.com"))
        #expect(Contact(parsing: "<dana@x.com>") == contact(nil, "dana@x.com"))
        #expect(Contact(parsing: "Dana<dana@x.com>") == contact("Dana", "dana@x.com"))
    }

    @Test func aSingleMailboxKeepsItsCommas() {
        #expect(Contact(parsing: "Levi, Dana <dana@x.com>") == contact("Levi, Dana", "dana@x.com"))
    }

    @Test func whatNeverClosesIsText() {
        #expect(Contact(parsing: #""Dana <dana@x.com>"#) == contact("Dana", "dana@x.com"))
        #expect(Contact(parsing: "dana (work") == contact(nil, "dana (work"))
        #expect(Contact(parsing: "Dana <dana@x.com") == contact(nil, "Dana <dana@x.com"))
        #expect(Contact(parsing: "") == contact(nil, ""))
    }

    @Test func aGroupGivesItsMembers() {
        #expect(Contact.list(parsing: "undisclosed-recipients:;").isEmpty)
        #expect(
            Contact.list(parsing: "Team: Dana <dana@x.com>, avi@x.com;, c@x.com") == [
                contact("Dana", "dana@x.com"), contact(nil, "avi@x.com"), contact(nil, "c@x.com"),
            ])
        // Without a semicolon to close a group, a colon is only text.
        #expect(Contact.list(parsing: "Re: plan <dana@x.com>") == [contact("Re: plan", "dana@x.com")])
    }

    @Test func semicolonsSplitAsCommasDo() {
        #expect(Contact.list(parsing: "a@x.com; b@x.com").map(\.address) == ["a@x.com", "b@x.com"])
    }
}

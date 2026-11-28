import Foundation
import Testing

@testable import MailCore

struct MessageLinkTests {
    private let account = AccountID(rawValue: "A1")
    private let appSchemes: Set = ["mailto", "goodmail-transfer"]

    private func link(_ string: String) throws -> MessageLink {
        MessageLink(try #require(URL(string: string)), account: account, appSchemes: appSchemes)
    }

    @Test(arguments: ["mailto:avi@example.com", "MAILTO:avi@example.com?cc=dana@example.com"])
    func mailtoLinksCompose(_ string: String) throws {
        guard case .compose(let draft) = try link(string) else {
            Issue.record("Expected a new message for \(string)")
            return
        }
        #expect(draft.accountID == account)
        #expect(draft.to.map(\.address) == ["avi@example.com"])
    }

    @Test(arguments: ["https://example.com/a", "tel:+15555550100", "sms:+15555550100", "zoommtg://zoom.us/join"])
    func otherLinksOpenOutside(_ string: String) throws {
        #expect(try link(string) == .outside(try #require(URL(string: string))))
    }

    @Test(arguments: [
        "goodmail-transfer://1?s=abc&k=def", "Goodmail-Transfer://1?s=abc", "file:///Applications/Calculator.app",
        "FILE:///etc/hosts", "notes/today", "#top",
    ])
    func aMessageCannotDriveTheAppOrOpenLocalFiles(_ string: String) throws {
        #expect(try link(string) == .refused)
    }

    @Test func schemesComeFromTheInfoPlist() {
        let info: [String: Any] = [
            "CFBundleURLTypes": [
                ["CFBundleURLName": "Mail", "CFBundleURLSchemes": ["mailto"]],
                ["CFBundleURLSchemes": ["Goodmail-Transfer"]],
                ["CFBundleURLName": "No schemes"],
            ]
        ]
        #expect(AppSchemes.schemes(in: info) == ["mailto", "goodmail-transfer"])
        #expect(AppSchemes.schemes(in: nil).isEmpty)
    }
}

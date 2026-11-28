import Foundation
import Testing
import WebKit

@testable import MailUI

/// A message's web view loads the body it was asked for and nothing else: a page that sends itself elsewhere, as with
/// `<meta http-equiv="refresh">`, stays the message, and the links the reader taps open outside.
struct BodyNavigationTests {
    private let body = URL(string: BodyNavigation.bodyAddress)
    private let remote = URL(string: "https://example.com/offer")

    private func decision(
        to url: URL?, _ type: WKNavigationType = .other, inMainFrame: Bool = true, awaitsBody: Bool = true
    ) -> BodyNavigation {
        BodyNavigation(to: url, type: type, inMainFrame: inMainFrame, awaitsBody: awaitsBody)
    }

    @Test func theBodysOwnPageLoadsWhileTheViewWaitsForIt() {
        #expect(decision(to: body) == .load)
    }

    /// A refresh, or anything else the page starts by itself, is `.other` in the main frame too.
    @Test func aPageThatSendsItselfToARemotePageIsRefused() {
        #expect(decision(to: remote, awaitsBody: false) == .refuse, "once the body is in")
        #expect(decision(to: remote) == .refuse, "and while another load of it is on its way")
    }

    @Test func nothingLoadsOnceTheBodyIsIn() {
        #expect(decision(to: body, awaitsBody: false) == .refuse, "a page can't blank itself either")
    }

    @Test func aFrameInsideTheBodyLoadsNothing() {
        #expect(decision(to: body, inMainFrame: false) == .refuse)
        #expect(decision(to: remote, inMainFrame: false) == .refuse)
    }

    @Test(arguments: [true, false], [true, false])
    func aLinkTheReaderTapsOpensOutside(inMainFrame: Bool, awaitsBody: Bool) throws {
        let link = try #require(remote)
        #expect(decision(to: link, .linkActivated, inMainFrame: inMainFrame, awaitsBody: awaitsBody) == .open(link))
    }

    @Test func aTapThatNamesNoAddressGoesNowhere() {
        #expect(decision(to: nil, .linkActivated) == .refuse)
    }

    @Test(arguments: [WKNavigationType.formSubmitted, .backForward, .reload, .formResubmitted])
    func whatIsNeitherTheBodyNorATapIsRefused(type: WKNavigationType) {
        #expect(decision(to: body, type) == .refuse)
        #expect(decision(to: remote, type) == .refuse)
    }
}

import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// A message shown in a real web view. The view lets one page load, the body's own, which it tells by what WebKit
/// says of that load (`BodyNavigation`): were that ever said differently, every card would stay blank, and these
/// would never see a height.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MessageBodyLoadTests {
    /// The smallest PNG there is, one transparent pixel.
    private let pixel = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABh6FO1AAAAABJRU5ErkJggg==")!

    private func message(html: String, logoToken: String? = nil) -> Message {
        var logo = MailCore.Attachment(
            id: "1.2", filename: "logo.png", mimeType: "image/png", size: 68, contentID: "logo@example.com",
            isInline: true)
        logo.fetchToken = logoToken
        return Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            from: Contact(name: "Dana", address: "dana@example.com"), subject: "Plan",
            date: Date(timeIntervalSince1970: 1_800_000_000), labelIDs: ["INBOX"], body: MessageBody(html: html),
            attachments: [logo])
    }

    /// Lays `view` out as a card would, without a window: the package's tests have no scene to make one in.
    private func layOut(_ view: MessageWebView) {
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.layoutIfNeeded()
    }

    @Test func aMessagesBodyLoadsAndReportsItsHeight() async {
        let (heights, report) = AsyncStream.makeStream(of: CGFloat.self)
        let view = MessageWebView(attachmentData: { _, _ in throw ProviderError.notFound })
        view.onLayout = { height, _ in report.yield(height) }
        layOut(view)

        view.show(.init(message: message(html: "<p>Thursday works for me.</p>"), allowsRemoteContent: false))

        for await height in heights {
            #expect(height > 1)
            break
        }
        #expect(view.previewText == nil, "the page has taken the place of the words shown while it loaded")
    }
}

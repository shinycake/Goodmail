import MailCore
import Testing
import WebKit

@testable import MailUI

/// A newsletter's card shows its page as soon as it is parsed, not once its pictures and fonts have all loaded.
@MainActor
struct MessageFirstPaintTests {
    /// A sender's web font shows its text in a fallback font while it loads, unless the sender chose otherwise.
    @Test(.timeLimit(.minutes(1)))
    func aSendersFontsSwapInUnlessItChoseOtherwise() async throws {
        let html = """
            <html><head><style>
            @font-face { font-family: 'Brand'; src: url('https://example.com/brand.woff'); }
            @FONT-FACE{font-family:'Strict';font-display:block;src:url('https://example.com/strict.woff')}
            </style></head><body><p style="font-family: Brand">Season 5</p></body></html>
            """
        let page = await MessageScriptPage.load(MessageBody(html: html), palette: .adaptive)

        let displays = try await page.view.evaluateJavaScript(
            "Object.fromEntries([...document.fonts].map((face) => [face.family.replace(/[\"']/g, ''), face.display]))")
        #expect(displays as? [String: String] == ["Brand": "swap", "Strict": "block"])
    }

    /// The hidden characters that let WebKit show the page go again: Find in the message can't land on them, and the
    /// card isn't sized for them.
    @Test(.timeLimit(.minutes(1)))
    func theCharactersThatShowThePageLeaveNothingBehind() async throws {
        let page = await MessageScriptPage.load(
            MessageBody(
                html: #"<html><body><img src="https://example.com/hero.jpg" width="600" height="400"></body></html>"#),
            palette: .adaptive)

        let text = try await page.view.evaluateJavaScript("document.body.textContent")
        #expect((text as? String)?.contains("...") == false)
    }
}

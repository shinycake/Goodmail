import Foundation
import MailCore
import Synchronization
import Testing
import UIKit

@testable import MailUI

/// A body's web view can take seconds to start, so the card shows the message's new words until it lays out. The
/// words are read off the main actor, so they come a moment after the card.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MessagePreviewTests {
    private func message(_ id: String, plain: String) -> Message {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: id), threadID: "t",
            from: Contact(name: "Dana", address: "dana@example.com"), subject: "Plan",
            date: Date(timeIntervalSince1970: 1_800_000_000), labelIDs: ["INBOX"], body: MessageBody(plain: plain))
    }

    /// A view that reads words as the reader does, or as `words` says.
    private func webView(
        words: @escaping @Sendable (MessageBody) async -> String = { ReplyText(body: $0).text }
    ) -> MessageWebView {
        MessageWebView(attachmentData: { _, _ in throw ProviderError.notFound }, words: words)
    }

    /// Returns once `view` has read `words` into its preview label, a turn of the main actor or two after they are
    /// read. The label is asked, not `previewText`, which is nil from the moment the message's own page has its
    /// height: a page that got there before the words would leave a wait on `previewText` to the suite's time limit.
    /// So the words show when this returns unless that page has reported, which `onLayout` tells.
    private func reads(_ words: String, in view: MessageWebView) async throws {
        let preview = try preview(of: view)
        while preview.text != words { await Task.yield() }
    }

    /// A read the test holds back until it opens it, whatever becomes of the task that waits.
    private final class HeldRead: Sendable {
        private enum State {
            case shut(CheckedContinuation<Void, Never>?)
            case open
        }

        private let state = Mutex(State.shut(nil))

        func pass() async {
            await withCheckedContinuation { waiting in
                let isOpen = state.withLock { state in
                    guard case .shut = state else { return true }
                    state = .shut(waiting)
                    return false
                }
                if isOpen { waiting.resume() }
            }
        }

        func open() {
            let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
                defer { state = .open }
                guard case .shut(let waiting) = state else { return nil }
                return waiting
            }
            waiting?.resume()
        }
    }

    /// The page in the view until this message's commits is the one before it, whose height isn't this message's
    /// (`BodyLoadTests` follows the load through).
    @Test func theNewWordsShowUntilTheBodysOwnPageHasItsHeight() async throws {
        let view = webView()
        var laidOut = 0
        view.onLayout = { _, _ in laidOut += 1 }
        view.show(
            .init(
                message: message("m", plain: "Sounds good, see you then\n\nOn Monday, Dana wrote:\n> Lunch?"),
                allowsRemoteContent: false))
        // Nothing has been awaited since `show`, so this message's page can't have committed, and the report can only
        // be from the page before it. After a wait the message's own page may be in, and its reports count.
        view.handle(["height": 86.0, "hasRemote": false])
        #expect(laidOut == 0)

        try await reads("Sounds good, see you then", in: view)
        #expect(
            view.previewText == "Sounds good, see you then" || laidOut > 0,
            "the words show until the message's own page reports its height")
    }

    /// Reading the words takes passes over the whole body, which the frame the card opens in doesn't wait for.
    @Test func theCardsFirstFrameWaitsForNoWords() async throws {
        let view = webView()
        view.show(.init(message: message("m", plain: "Sounds good"), allowsRemoteContent: false))
        #expect(view.previewText == nil, "not read on the main actor as the card is made")

        try await reads("Sounds good", in: view)
    }

    @Test func anotherMessageStartsFromItsWords() async throws {
        let view = webView()
        view.show(.init(message: message("m", plain: "Sounds good"), allowsRemoteContent: false))
        try await reads("Sounds good", in: view)
        view.show(.init(message: message("n", plain: "Another one"), allowsRemoteContent: true))
        #expect(try preview(of: view).text == nil, "the message before it has gone, and its words with it")
        #expect(view.previewText == nil)

        try await reads("Another one", in: view)
    }

    /// The words of a message replaced while they were being read belong to no card: read at last, after the next
    /// message's are showing, they are dropped.
    @Test func aMessageReplacedBeforeItsWordsWereReadNeverShowsThem() async throws {
        let slow = HeldRead()
        let view = webView(words: { body in
            let words = ReplyText(body: body).text
            if words == "Sounds good" { await slow.pass() }
            return words
        })
        view.show(.init(message: message("m", plain: "Sounds good"), allowsRemoteContent: false))
        view.show(.init(message: message("n", plain: "Another one"), allowsRemoteContent: false))
        try await reads("Another one", in: view)

        slow.open()
        // The read goes on at the main actor's next turn, and would put its words in the label there. The label is
        // asked, not `previewText`: the page loads meanwhile, and `previewText` is nil once it has its height.
        for _ in 0..<100 { await Task.yield() }
        #expect(try preview(of: view).text == "Another one")
    }

    /// Loading a message's remote images, or a change to its labels, leaves the words that show.
    @Test func theSameMessageShownAgainKeepsItsWords() async throws {
        let view = webView()
        view.show(.init(message: message("m", plain: "Sounds good"), allowsRemoteContent: false))
        try await reads("Sounds good", in: view)
        // The words, or nil if the message's page has its height by now.
        let showing = view.previewText
        view.show(.init(message: message("m", plain: "Sounds good"), allowsRemoteContent: true))
        #expect(try preview(of: view).text == "Sounds good", "not taken away to be read again")
        #expect(view.previewText == showing)
    }

    /// The label the words show in: the first thing in the view's stack, above the page.
    private func preview(of view: MessageWebView) throws -> UILabel {
        let stack = try #require(view.subviews.compactMap { $0 as? UIStackView }.first)
        return try #require(stack.arrangedSubviews.first as? UILabel)
    }

    /// A message that is all quote has no words of its own. Once that is read, the label the last message's words
    /// showed in goes, rather than stay as an empty line above the page.
    @Test func aBodyWithNoWordsTakesThePreviewAway() async throws {
        let view = webView()
        let preview = try preview(of: view)
        var laidOut = 0
        view.onLayout = { _, _ in laidOut += 1 }
        view.show(.init(message: message("m", plain: "Sounds good"), allowsRemoteContent: false))
        try await reads("Sounds good", in: view)
        #expect(!preview.isHidden || laidOut > 0, "showing, unless the message's page has its height by now")

        view.show(.init(message: message("n", plain: "> Lunch?"), allowsRemoteContent: false))
        // The label has no text from the moment the last message goes, and is hidden with it. It has text again,
        // empty as it is, once this message's words are read: so this never ends if they are never delivered.
        try await reads("", in: view)
        #expect(preview.isHidden, "an empty line doesn't show")
        #expect(view.previewText == nil)
    }
}

import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// Sharing a conversation says it is under way, and Cancel stops it.
@MainActor
struct ConversationExporterTests {
    /// Keeps what it is asked to present: the package's tests have no window to present in.
    private final class RecordingPresenter: UIViewController {
        var presented: [UIViewController] = []

        override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
            presented.append(controller)
        }
    }

    /// A fetch that is cancelled throws its own error, as `URLSession` throws `URLError.cancelled`, not
    /// `CancellationError`. The reader asked for that, so it opens neither the share sheet nor an alert.
    @Test(.timeLimit(.minutes(1)))
    func cancelStopsASharingQuietly() async throws {
        let presenter = RecordingPresenter()
        let exporter = ConversationExporter(
            presenter: presenter, directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let (fetching, fetches) = AsyncStream<Void>.makeStream()
        let message = Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            from: Contact(name: "Dana", address: "dana@example.com"), subject: "Plan",
            date: Date(timeIntervalSince1970: 1_800_000_000), body: MessageBody(plain: "Thursday works."))
        let conversation = ConversationExporter.Conversation(
            subject: "Plan", messages: [message], appearance: { _ in .light }, allowsRemoteContent: [],
            attachmentData: { _, _ in Data() },
            source: { _ in
                fetches.yield()
                do {
                    try await Task.sleep(for: .seconds(600))
                } catch {
                    throw URLError(.cancelled)
                }
                return Data()
            })

        exporter.export(conversation, to: .share(.message), anchor: UIBarButtonItem())
        for await _ in fetching { break }
        let progress = try #require(presenter.view.subviews.lazy.compactMap { $0 as? ExportProgressView }.first)
        let cancel = try #require(Self.buttons(in: progress).first)
        cancel.sendActions(for: .primaryActionTriggered)

        // The capsule goes once the export has stopped.
        while progress.superview != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(presenter.presented.isEmpty, "no share sheet, and no alert that the export failed")
    }

    private static func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
    }
}

import Foundation
import MailCore
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import MailUI

/// Every file the picker takes, picked in Files or captured, goes through one queue that its place finishing stops:
/// none lands in a message that has gone, as a reader left or a composer that sent. A file picked in Files comes as
/// the picker's copy of it, which is deleted whatever becomes of the file.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AttachmentPickerTests {
    /// The files that landed.
    @MainActor
    final class Landed {
        var names: [String] = []
    }

    /// A file of `bytes` bytes, three unless said, as the Files picker's copy of one picked.
    private func file(_ name: String, bytes: Int = 3) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    /// A photo or video as Photos hands it over: a provider that copies its file to disk when asked.
    private func photo(named name: String, bytes: Int) throws -> NSItemProvider {
        let url = try file("\(name).png", bytes: bytes)
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(for: .png) { completion in
            completion(url, false, nil)
            return nil
        }
        return provider
    }

    private static func descendants(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    private func pick(_ urls: [URL], in picker: AttachmentPicker) {
        picker.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.item]), didPickDocumentsAt: urls)
    }

    private func isThere(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Returns once the copy at `url` is deleted, which it is as the picker lets go of it: a turn or two after its
    /// file landed or was turned away.
    private func deleted(_ url: URL) async {
        while isThere(url) { await Task.yield() }
    }

    /// A screen that keeps what is presented on it instead of showing it.
    private final class Screen: UIViewController {
        private(set) var alerts: [UIAlertController] = []

        override func present(_ presented: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
            if let alert = presented as? UIAlertController { alerts.append(alert) }
        }
    }

    @Test func filesAndCapturesLandInTheOrderChosen() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        let notes = try file("notes.txt")
        pick([notes], in: picker)
        picker.attach { DraftAttachment(filename: "scan.pdf", mimeType: "application/pdf", data: Data([1])) }
        while landed.names.count < 2 { await Task.yield() }
        #expect(landed.names == [notes.lastPathComponent, "scan.pdf"])
    }

    /// A capture that waits until the test opens it, and says when it has started.
    private struct HeldCapture {
        let started: AsyncStream<Void>
        let open: AsyncStream<Void>.Continuation
        let prepare: CapturedAttachment.Preparation

        init(named name: String) {
            let (started, starting) = AsyncStream.makeStream(of: Void.self)
            let (gate, open) = AsyncStream.makeStream(of: Void.self)
            self.started = started
            self.open = open
            prepare = {
                starting.yield()
                for await _ in gate { break }
                return DraftAttachment(filename: name, mimeType: "application/pdf", data: Data([1]))
            }
        }

        func waitUntilStarted() async {
            for await _ in started { break }
        }
    }

    @Test func aFilePreparedAsThePlaceFinishesNeverLands() async {
        let landed = Landed()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        let capture = HeldCapture(named: "scan.pdf")
        picker.attach(capture.prepare)
        await capture.waitUntilStarted()
        picker.finish()
        capture.open.yield()
        for _ in 0..<50 { await Task.yield() }
        #expect(landed.names.isEmpty)
    }

    /// A capture that fails says so, and the ones chosen after it still land.
    @Test func aFailedCaptureLeavesTheQueueGoing() async {
        struct Broken: Error {}
        let landed = Landed()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        picker.attach { throw Broken() }
        picker.attach { throw CancellationError() }
        picker.attach { DraftAttachment(filename: "after.pdf", mimeType: "application/pdf", data: Data([1])) }
        while landed.names.isEmpty { await Task.yield() }
        #expect(landed.names == ["after.pdf"])
    }

    /// Files a chat reply was still preparing as it went stay out of the next reply.
    @Test func aChatReplySentDropsWhatItWasStillPreparing() async throws {
        let bar = ChatComposerBar()
        var sent: [[DraftAttachment]] = []
        bar.onSend = { _, attachments, _ in sent.append(attachments) }
        let capture = HeldCapture(named: "late.pdf")
        bar.picker.attach(capture.prepare)
        await capture.waitUntilStarted()
        let textView = try #require(Self.descendants(of: bar).compactMap { $0 as? UITextView }.first)
        textView.text = "On my way"
        bar.textViewDidChange(textView)
        bar.send()
        capture.open.yield()
        for _ in 0..<50 { await Task.yield() }
        #expect(sent.map(\.count) == [0])
        #expect(bar.unsent == nil, "nothing landed in the emptied field")
    }

    // MARK: - Room

    /// A file that can't go with the message is turned away by its size on disk, before any of it is read, and the
    /// ones chosen after it still land.
    @Test func aFileTooLargeForTheMessageIsLeftOutUnread() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { 10 }, add: { landed.names.append($0.filename) })
        pick([try file("video.mov", bytes: 11)], in: picker)
        picker.attach { DraftAttachment(filename: "after.pdf", mimeType: "application/pdf", data: Data([1])) }
        while landed.names.isEmpty { await Task.yield() }
        #expect(landed.names == ["after.pdf"])
    }

    /// Each file is measured against the room left once the ones before it are in.
    @Test func theRoomIsAskedAsEachFilesTurnComes() async throws {
        let landed = Landed()
        var room = 5
        let picker = AttachmentPicker(
            room: { room },
            add: {
                room -= $0.size
                landed.names.append($0.filename)
            })
        let first = try file("first.txt")
        pick([first, try file("second.txt")], in: picker)
        picker.attach { DraftAttachment(filename: "after.pdf", mimeType: "application/pdf", data: Data([1])) }
        while landed.names.count < 2 { await Task.yield() }
        #expect(landed.names == [first.lastPathComponent, "after.pdf"], "three bytes fit in five, three more don't")
    }

    // MARK: - The picker's copies

    @Test func theCopyOfAFileThatLandedIsDeleted() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        let notes = try file("notes.txt")
        pick([notes], in: picker)
        while landed.names.isEmpty { await Task.yield() }
        await deleted(notes)
    }

    /// The copy of a file too large to attach can be gigabytes, and is no use to anyone.
    @Test func theCopyOfAFileTooLargeForTheMessageIsDeleted() async throws {
        let screen = Screen()
        let picker = AttachmentPicker(room: { 10 }, add: { _ in })
        picker.presenter = screen
        let video = try file("video.mov", bytes: 11)
        pick([video], in: picker)
        while screen.alerts.isEmpty { await Task.yield() }
        await deleted(video)
    }

    /// A file chosen and silently left out would look attached until the message arrived without it.
    @Test func aFileThatCannotBeReadSaysSo() async throws {
        let landed = Landed()
        let screen = Screen()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        picker.presenter = screen
        let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-gone.txt")
        pick([missing], in: picker)
        picker.attach { DraftAttachment(filename: "after.pdf", mimeType: "application/pdf", data: Data([1])) }
        while landed.names.isEmpty { await Task.yield() }
        #expect(screen.alerts.map(\.title) == ["Couldn't Attach"])
        #expect(landed.names == ["after.pdf"], "and the ones chosen after it still land")
    }

    /// Files still waiting for their turn when the message goes are never read, and their copies go with them.
    @Test func finishingDeletesTheCopiesOfFilesStillWaiting() async throws {
        let picker = AttachmentPicker(room: { .max }, add: { _ in })
        let capture = HeldCapture(named: "scan.pdf")
        picker.attach(capture.prepare)
        await capture.waitUntilStarted()
        let waiting = [try file("a.txt"), try file("b.txt")]
        pick(waiting, in: picker)

        picker.finish()
        capture.open.yield()

        for copy in waiting { await deleted(copy) }
    }

    /// A sheet can outlive its place, as a chat reply sent while Files was still up.
    @Test func theCopyOfAFilePickedAfterThePlaceFinishedIsDeleted() throws {
        let picker = AttachmentPicker(room: { .max }, add: { _ in })
        picker.finish()
        let late = try file("late.txt")
        pick([late], in: picker)
        #expect(!isThere(late))
    }

    // MARK: - Photos

    @Test func aPickedPhotoIsAttachedFromItsFileUnderItsName() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { 10 }, add: { landed.names.append($0.filename) })
        picker.attach(photo: try photo(named: "IMG_0042", bytes: 10))
        while landed.names.isEmpty { await Task.yield() }
        #expect(landed.names == ["IMG_0042.png"])
    }

    @Test func aPickedVideoTooLargeForTheMessageIsLeftOut() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { 10 }, add: { landed.names.append($0.filename) })
        picker.attach(photo: try photo(named: "IMG_0043", bytes: 11))
        picker.attach(photo: try photo(named: "IMG_0044", bytes: 4))
        while landed.names.isEmpty { await Task.yield() }
        #expect(landed.names == ["IMG_0044.png"])
    }

    /// A long video can take a while to come out of the library. Finishing the picker, as sending the reply or
    /// leaving the reader does, stops the copy rather than let it run on for a message that has gone.
    @Test func finishingStopsAPhotoStillBeingCopied() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        let (copying, started) = AsyncStream.makeStream(of: Void.self)
        let (stopped, stopping) = AsyncStream.makeStream(of: Void.self)
        let provider = NSItemProvider()
        // A copy that never ends by itself, and says when it is told to stop.
        provider.registerFileRepresentation(for: .movie) { _ in
            let progress = Progress(totalUnitCount: 100)
            progress.cancellationHandler = { stopping.yield() }
            started.yield()
            return progress
        }
        picker.attach(photo: provider)
        for await _ in copying { break }

        picker.finish()
        for await _ in stopped { break }
        #expect(landed.names.isEmpty)
    }

    /// A sheet still up keeps its picker, finished and let go by its place, so its buttons can still dismiss it.
    @Test func aSheetKeepsThePickerThatPresentedIt() {
        let sheet = UIViewController()
        weak var kept: AttachmentPicker?
        do {
            let picker = AttachmentPicker(room: { .max }, add: { _ in })
            kept = picker
            picker.present(sheet)
            picker.finish()
        }
        #expect(kept != nil)
        withExtendedLifetime(sheet) {}
    }

    @Test func filesPickedAsThePlaceFinishesNeverLand() async throws {
        let landed = Landed()
        let picker = AttachmentPicker(room: { .max }, add: { landed.names.append($0.filename) })
        pick([try file("a.txt"), try file("b.txt")], in: picker)
        picker.attach { DraftAttachment(filename: "scan.pdf", mimeType: "application/pdf", data: Data([1])) }
        picker.finish()
        pick([try file("late.txt")], in: picker)
        for _ in 0..<50 { await Task.yield() }
        #expect(landed.names.isEmpty)
    }
}

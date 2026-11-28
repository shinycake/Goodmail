import MailCore
import ObjectiveC
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

/// Takes files for a message from the places `AttachmentSource` names: picked photos and files, a photo from the
/// camera, or a scan as one PDF. Every one goes through one queue, prepared one at a time off the main actor, and
/// lands through `add` in the order it was chosen, until the place that owns the picker finishes it. A picked photo,
/// video or file is measured on disk first and read only when the message has room for it; a file comes as the
/// picker's copy of it, deleted whatever becomes of it (`PickedFile`). The composer and the chat's quick reply each
/// own one.
final class AttachmentPicker: NSObject {
    /// The screen the pickers and any alert present from.
    weak var presenter: UIViewController?
    private let room: () -> Int
    private let add: (DraftAttachment) -> Void
    /// Whether files are still taken. Only `queue` and `finish` change it.
    private var phase = Phase.open

    private enum Phase {
        /// Taking files, none chosen yet.
        case open
        /// Taking files: `queue` holds the ones chosen and not yet prepared, which `preparing` works through.
        case accepting(queue: AsyncStream<Chosen>.Continuation, preparing: Task<Void, Never>)
        /// The place is gone: nothing more is picked, prepared or added.
        case finished
    }

    /// Something chosen to attach, before it is read or encoded.
    private enum Chosen {
        case photo(NSItemProvider)
        case file(PickedFile)
        case capture(CapturedAttachment.Preparation)
    }

    /// `room` is how many more bytes of files the message can take, asked as each file's turn comes; `add` takes
    /// each file once it is read.
    init(room: @escaping () -> Int, add: @escaping (DraftAttachment) -> Void) {
        self.room = room
        self.add = add
        super.init()
    }

    isolated deinit {
        finish()
    }

    /// Stops taking files, the one being prepared and every one waiting included: the message they were for is gone.
    /// Whatever was still being read is dropped, not attached to whatever the place writes next, a photo or video
    /// still being copied out of the library stops copying, and the copies of files still waiting go with the queue
    /// (`PickedFile`).
    func finish() {
        if case .accepting(let queue, let preparing) = phase {
            queue.finish()
            preparing.cancel()
        }
        phase = .finished
    }

    /// Prepares what is chosen, one at a time, in order, until the picker finishes. The phase alone decides whether
    /// what was prepared still lands: a capture that fails says so and the queue goes on.
    private func startPreparing() -> Phase {
        let (chosen, queue) = AsyncStream.makeStream(of: Chosen.self)
        let preparing = Task { [weak self] in
            for await next in chosen {
                // Asked now, with every file chosen before this one already in the message.
                guard let room = self?.room() else { return }
                let prepared = await Self.prepare(next, room: room)
                guard let self, case .accepting = phase else { return }
                switch prepared {
                case .ready(let attachment): add(attachment)
                case .tooLarge: tooLarge()
                case .failed: couldNotPrepare()
                }
            }
        }
        return .accepting(queue: queue, preparing: preparing)
    }

    /// What preparing one choice came to.
    private enum Prepared {
        case ready(DraftAttachment)
        /// The file would take the message past its limit, so none of it was read.
        case tooLarge
        /// It couldn't be read, encoded or downloaded. The reader is told: a file chosen and silently left out looks
        /// attached until the message arrives without it.
        case failed
    }

    /// One action per source this device has, in menu order.
    func actions() -> [UIAction] {
        AttachmentSource.available(on: .current).map { source in
            UIAction(title: source.title, image: UIImage(systemName: source.symbol)) { [weak self] _ in
                self?.choose(source)
            }
        }
    }

    func choose(_ source: AttachmentSource) {
        if case .finished = phase { return }
        switch source {
        case .photoLibrary:
            var configuration = PHPickerConfiguration()
            configuration.selectionLimit = 0
            configuration.preferredAssetRepresentationMode = .compatible
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            present(picker)
        case .file:
            // A copy of each file, which the picker downloads first when it has to (`PickedFile`).
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.allowsMultipleSelection = true
            picker.delegate = self
            present(picker)
        case .camera:
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = self
            present(picker)
        case .scan:
            let scanner = VNDocumentCameraViewController()
            scanner.delegate = self
            present(scanner)
        }
    }

    /// Presents `sheet`, which keeps this picker, its delegate, for as long as the sheet lives. The place can let the
    /// picker go while the sheet is up, as a chat reply sent or a reader left does, and a sheet whose delegate is gone
    /// can't be dismissed: its delegate methods dismiss it before anything else, finished or not.
    func present(_ sheet: UIViewController) {
        // Safe: the key is a byte allocated once and never freed, used only for its address; the runtime retains the
        // picker for the sheet and releases it with the sheet.
        unsafe objc_setAssociatedObject(sheet, Self.sheetKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        presenter?.present(sheet, animated: true)
    }

    /// The key a sheet keeps its picker under.
    private static let sheetKey = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    /// Queues a capture to be prepared off the main actor and attached after the ones chosen before it.
    func attach(_ make: @escaping CapturedAttachment.Preparation) {
        queue(.capture(make))
    }

    /// Queues what was chosen, to be prepared and attached after the ones chosen before it.
    private func queue(_ chosen: Chosen) {
        switch phase {
        case .finished: return
        case .open: phase = startPreparing()
        case .accepting: break
        }
        guard case .accepting(let queue, _) = phase else { return }
        queue.yield(chosen)
    }

    /// Reads or encodes what was chosen into its attachment. A picked photo, video or file is measured on disk
    /// against `room` first, so one that can't go with the message, as a long video, never passes through memory.
    private static func prepare(_ chosen: Chosen, room: Int) async -> Prepared {
        switch chosen {
        case .photo(let provider):
            return await photo(from: provider, room: room)
        case .file(let file):
            switch await measured(file, room: room) {
            case .fits(let data):
                return .ready(
                    attachment(
                        data: data, filename: file.url.lastPathComponent,
                        type: UTType(filenameExtension: file.url.pathExtension)))
            case .tooLarge: return .tooLarge
            case nil: return .failed
            }
        case .capture(let make):
            do {
                return .ready(try await make())
            } catch {
                return .failed
            }
        }
    }

    static func attachment(data: Data, filename: String, type: UTType?) -> DraftAttachment {
        DraftAttachment(
            filename: filename, mimeType: type?.preferredMIMEType ?? "application/octet-stream", data: data)
    }

    /// Says that a file can't go with the message, since it would take it past what Gmail accepts.
    private func tooLarge() {
        say(UIAlertController.fileTooLarge())
    }

    /// Presents `alert` once the presenter can take it. A file is measured in milliseconds, sooner than the sheet it
    /// was picked in has gone, and UIKit drops whatever is presented on a screen whose sheet is still on its way
    /// out: the alert waits for the sheet's dismissal to end.
    private func say(_ alert: UIAlertController) {
        guard let presenter else { return }
        guard let leaving = presenter.presentedViewController, leaving.isBeingDismissed,
            let dismissal = leaving.transitionCoordinator
        else { return presenter.present(alert, animated: true) }
        dismissal.animate(alongsideTransition: nil) { [weak presenter] _ in
            presenter?.present(alert, animated: true)
        }
    }

    private func couldNotPrepare() {
        if case .finished = phase { return }
        let alert = UIAlertController(
            title: String(localized: "Couldn't Attach", table: "Compose", bundle: .module, comment: "Alert title"),
            message: String(
                localized: "Goodmail couldn't prepare that for the message.", table: "Compose", bundle: .module,
                comment: "Alert when a photo or scan can't be turned into a file"),
            preferredStyle: .alert)
        alert.addAction(
            UIAlertAction(
                title: String(localized: "OK", table: "Compose", bundle: .module, comment: "Dismiss"), style: .default))
        say(alert)
    }
}

extension AttachmentPicker: PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        for result in results { attach(photo: result.itemProvider) }
    }

    /// Queues a photo or video picked in Photos, which its provider hands over when its turn comes.
    func attach(photo provider: NSItemProvider) {
        queue(.photo(provider))
    }

    /// The provider copies the photo or video to disk, where it is measured, and only one that fits is read
    /// (`SharedItems.file`): asked for as data, a long video would be loaded whole before anything could turn it
    /// away. Cancelling the task, as `finish` does, stops the copy.
    private static func photo(from provider: NSItemProvider, room: Int) async -> Prepared {
        let types = provider.registeredContentTypes
        guard let type = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) ?? types.first
        else { return .failed }
        switch await SharedItems.file(of: provider, as: type, room: room) {
        case .file(let attachment): return .ready(attachment)
        case .tooLarge: return .tooLarge
        // Not there to copy, as a photo in iCloud with no network. A copy `finish` stopped ends here too, and says
        // nothing: the queue stops before anything is said for it.
        case .page, .text, .link, nil: return .failed
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        // Each is the picker's copy, the app's to delete from here on, taken or not: one picked in a sheet that
        // outlived its place is deleted as it is dropped.
        for url in urls { queue(.file(PickedFile(copy: url))) }
    }

    /// Measures a picked file's copy and reads it when it fits, off the main actor: it can be tens of megabytes, and
    /// one that doesn't fit can be gigabytes.
    @concurrent private static func measured(_ file: PickedFile, room: Int) async -> MeasuredFile? {
        file.measured(room: room)
    }
}

extension AttachmentPicker: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func imagePickerController(
        _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        let image = info[.originalImage] as? UIImage
        let date = Date()
        picker.dismiss(animated: true) { [self] in
            guard let image else { return couldNotPrepare() }
            attach { try await CapturedAttachment.photo(image, at: date) }
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }
}

extension AttachmentPicker: VNDocumentCameraViewControllerDelegate {
    func documentCameraViewController(
        _ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan
    ) {
        let pages = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
        let date = Date()
        controller.dismiss(animated: true) { [self] in
            attach { try await CapturedAttachment.scan(pages: pages, at: date) }
        }
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        controller.dismiss(animated: true)
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) {
        controller.dismiss(animated: true) { [self] in couldNotPrepare() }
    }
}

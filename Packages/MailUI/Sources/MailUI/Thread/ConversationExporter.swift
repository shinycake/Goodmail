import MailCore
import UIKit

/// The reader's Share menu: the conversation as a PDF, plain text, `.eml` files, an `.mbox` archive or all of them
/// in one `.zip` through the share sheet, or printed. One export at a time: it owns the task that makes the files,
/// cancels it when the reader leaves or Cancel is tapped, and says it is under way meanwhile (`ExportProgressView`).
final class ConversationExporter {
    enum Destination {
        case print
        case share(ExportFormat)
    }

    /// What one export reads: the messages, the appearance each shows in as it is shared, what each may load, and
    /// where their inline images and raw sources come from.
    struct Conversation {
        let subject: String
        let messages: [Message]
        /// Light or dark, as the reader shows the message at the moment of sharing, sun button included. The PDF and
        /// print follow it; text, `.eml` and `.mbox` carry no colors of their own.
        let appearance: (Message.ID) -> UIUserInterfaceStyle
        let allowsRemoteContent: Set<Message.ID>
        let attachmentData: (Attachment, Message.ID) async throws -> Data
        let source: (Message.ID) async throws -> Data
    }

    /// One file an export makes, under the name the share sheet shows.
    private nonisolated struct File {
        let name: String
        let data: Data
    }

    private weak var presenter: UIViewController?
    private var exporting: Task<Void, Never>?
    private let directory: URL

    init(
        presenter: UIViewController, directory: URL = FileManager.default.temporaryDirectory.appending(path: "Export")
    ) {
        self.presenter = presenter
        self.directory = directory
    }

    deinit {
        exporting?.cancel()
    }

    /// The toolbar's Share button: a menu of the formats, then Print, for the conversation `conversation` returns
    /// when one is chosen. When the toolbar is full it moves into the toolbar's More menu as a submenu. The share
    /// sheet and the print panel point from the item `anchor` returns, the button that shows the menu.
    func shareItem(
        anchor: @escaping () -> UIBarButtonItem?, conversation: @escaping () -> Conversation?
    ) -> UIBarButtonItem {
        let item = UIBarButtonItem(
            title: String(
                localized: "Share", table: "Print", bundle: .module,
                comment: "Toolbar menu: share or print the conversation"),
            image: UIImage(systemName: "square.and.arrow.up"))
        func action(_ title: String, _ symbol: String, _ destination: Destination) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in
                guard let anchor = anchor(), let conversation = conversation() else { return }
                self?.export(conversation, to: destination, anchor: anchor)
            }
        }
        let formats = ExportFormat.allCases.map { action($0.title, $0.symbol, .share($0)) }
        let print = action(
            String(localized: "Print…", table: "Print", bundle: .module, comment: "Prints the conversation"),
            "printer", .print)
        item.menu = UIMenu(children: [UIMenu(options: .displayInline, children: formats), print])
        return item
    }

    func export(_ conversation: Conversation, to destination: Destination, anchor: UIBarButtonItem) {
        guard exporting == nil, !conversation.messages.isEmpty else { return }
        let progress = ExportProgressView { [weak self] in self?.exporting?.cancel() }
        if let presenter { progress.present(in: presenter.view) }
        exporting = Task { [weak self] in
            defer {
                progress.dismiss()
                self?.exporting = nil
            }
            do {
                switch destination {
                case .print:
                    let pdf = try await Self.pdf(of: conversation)
                    try Task.checkCancellation()
                    self?.printPDF(pdf, named: conversation.subject, anchor: anchor)
                case .share(let format):
                    let files = try await Self.files(of: conversation, as: format)
                    guard let directory = self?.directory else { return }
                    let urls = try await Self.written(files, to: directory)
                    // Cancel came as the last of the work finished, which then offers nothing.
                    try Task.checkCancellation()
                    self?.share(urls, anchor: anchor)
                }
            } catch {
                // A cancelled export stops with whatever error its work threw, a fetch's own included, and was
                // asked for: nothing failed.
                guard !Task.isCancelled else { return }
                self?.presentFailure(error)
            }
        }
    }

    /// The contents of each file `format` makes, under its name.
    private static func files(of conversation: Conversation, as format: ExportFormat) async throws -> [File] {
        let fallback = String(
            localized: "Conversation", table: "Print", bundle: .module, comment: "Exported file name, no subject")
        func name(_ format: ExportFormat) -> String {
            ExportFilename.name(for: conversation.subject, fallback: fallback, extension: format.fileExtension)
        }
        func messageFiles(_ sources: [Data]) -> [File] {
            let names = ExportFilename.names(
                for: conversation.subject, count: sources.count, fallback: fallback,
                extension: ExportFormat.message.fileExtension)
            return zip(names, sources).map(File.init)
        }
        func archiveFile(_ sources: [Data]) async -> File {
            let entries = zip(conversation.messages, sources).map { message, source in
                MboxArchive.Entry(source: source, sender: message.from.address, date: message.date)
            }
            return await mbox(entries, named: name(.archive))
        }
        switch format {
        case .pdf:
            return [File(name: name(.pdf), data: try await pdf(of: conversation))]
        case .text:
            return [File(name: name(.text), data: Data(text(of: conversation).utf8))]
        case .message:
            return messageFiles(try await sources(of: conversation))
        case .archive:
            return [await archiveFile(try await sources(of: conversation))]
        case .zip:
            // The other formats' files, each made once: the sources feed both the `.eml` files and the `.mbox`.
            let sources = try await sources(of: conversation)
            let files =
                [
                    File(name: name(.pdf), data: try await pdf(of: conversation)),
                    File(name: name(.text), data: Data(text(of: conversation).utf8)),
                ] + messageFiles(sources) + [await archiveFile(sources)]
            return [try await zipped(files, named: name(.zip))]
        }
    }

    /// The `.mbox` made away from the main actor, since a long thread's sources run to megabytes.
    @concurrent private static func mbox(_ entries: [MboxArchive.Entry], named name: String) async -> File {
        File(name: name, data: MboxArchive.data(for: entries))
    }

    /// The files in one `.zip`, made away from the main actor, since a PDF and every source run to megabytes.
    @concurrent private static func zipped(_ files: [File], named name: String) async throws -> File {
        let entries = files.map { ZipArchive.Entry(name: $0.name, data: $0.data) }
        return File(name: name, data: try ZipArchive.data(for: entries, modified: .now))
    }

    private static func pdf(of conversation: Conversation) async throws -> Data {
        try await ConversationPDF.data(
            for: conversation.messages, subject: conversation.subject, appearance: conversation.appearance,
            allowsRemoteContent: conversation.allowsRemoteContent, attachmentData: conversation.attachmentData)
    }

    /// Each message's raw source, oldest first, fetched one after another so a long thread doesn't flood the
    /// provider with requests.
    private static func sources(of conversation: Conversation) async throws -> [Data] {
        var sources: [Data] = []
        for message in conversation.messages {
            try Task.checkCancellation()
            sources.append(try await conversation.source(message.id))
        }
        return sources
    }

    private static func text(of conversation: Conversation) -> String {
        let labels = ConversationText.Labels(
            from: String(localized: "From:", table: "Print", bundle: .module, comment: "Printed header label"),
            to: String(localized: "To:", table: "Print", bundle: .module, comment: "Printed header label"),
            cc: String(localized: "Cc:", table: "Print", bundle: .module, comment: "Printed header label"),
            date: String(localized: "Date:", table: "Print", bundle: .module, comment: "Printed header label"))
        return ConversationText.text(for: conversation.messages, subject: conversation.subject, labels: labels) {
            $0.date.formatted(date: .long, time: .shortened)
        }
    }

    private func printPDF(_ pdf: Data, named subject: String, anchor: UIBarButtonItem) {
        guard presenter != nil else { return }
        let info = UIPrintInfo.printInfo()
        info.jobName = subject
        info.outputType = .general
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = pdf
        controller.present(from: anchor, animated: true)
    }

    /// Writes the files where the share sheet can offer them to save or send, away from the main actor.
    @concurrent private static func written(_ files: [File], to directory: URL) async throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try files.map { file in
            let url = directory.appending(path: file.name)
            try file.data.write(to: url, options: .atomic)
            return url
        }
    }

    /// Offers the written files to save or send.
    private func share(_ urls: [URL], anchor: UIBarButtonItem) {
        guard let presenter else { return }
        let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceItem = anchor
        presenter.present(sheet, animated: true)
    }

    private func presentFailure(_ error: any Error) {
        let alert = UIAlertController(
            title: String(
                localized: "Couldn’t Export the Conversation", table: "Print", bundle: .module,
                comment: "Alert title when making the conversation's PDF, text or mail files for sharing or print fails"
            ),
            message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(
            UIAlertAction(
                title: String(localized: "OK", table: "Print", bundle: .module, comment: "Dismiss"), style: .default))
        presenter?.present(alert, animated: true)
    }
}

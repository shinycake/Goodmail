import MailCore
import UIKit

/// The rows a mailbox list shows: the view model's sections as the list last took them, and each thread by its id.
struct ShownRows {
    private var sections: [MailboxViewModel.Section] = []
    private var threads: [ThreadSummary.ID: ThreadSummary] = [:]

    var isEmpty: Bool { threads.isEmpty }

    subscript(id: ThreadSummary.ID) -> ThreadSummary? { threads[id] }

    func title(of section: MailboxSection) -> String? {
        sections.first { $0.id == section }?.title
    }

    /// What taking new sections does to the list.
    enum Taking {
        /// They are the rows shown already. These are the same rows over the sections' own storage rather than a
        /// copy of it: arrays that share their storage are equal without a look at their elements, so the same
        /// sections asked about again, as on every tap in Select mode, cost nothing to tell from new ones however
        /// long the mailbox is.
        case same(ShownRows)
        case changed(Change)
    }

    struct Change {
        /// The rows once the list has taken the sections.
        let rows: ShownRows
        /// The sections' rows in order, with those whose thread changed marked to be drawn again.
        let snapshot: NSDiffableDataSourceSnapshot<MailboxSection, ThreadSummary.ID>
        /// The threads the list showed that it shows no longer.
        let left: [ThreadSummary]
        /// The sections that stay under a new title: only their headers need redrawing. A section coming or going
        /// changes no other section's header, so it redraws none.
        let retitled: [MailboxSection]
    }

    func taking(_ sections: [MailboxViewModel.Section]) -> Taking {
        guard sections != self.sections else { return .same(ShownRows(sections: sections, threads: threads)) }
        var snapshot = NSDiffableDataSourceSnapshot<MailboxSection, ThreadSummary.ID>()
        var changed: [ThreadSummary.ID] = []
        var threads: [ThreadSummary.ID: ThreadSummary] = [:]
        threads.reserveCapacity(self.threads.count)
        for section in sections {
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.threads.map(\.id), toSection: section.id)
            for thread in section.threads {
                if let previous = self.threads[thread.id], previous != thread { changed.append(thread.id) }
                threads[thread.id] = thread
            }
        }
        snapshot.reconfigureItems(changed)
        return .changed(
            Change(
                rows: ShownRows(sections: sections, threads: threads),
                snapshot: snapshot,
                left: self.threads.values.filter { threads[$0.id] == nil },
                retitled: sections.compactMap { section in
                    title(of: section.id).flatMap { $0 == section.title ? nil : section.id }
                }))
    }
}

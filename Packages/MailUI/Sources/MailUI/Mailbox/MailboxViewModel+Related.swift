import Foundation
import MailCore

extension MailboxViewModel {
    /// Search by meaning's threads below the search's own, without those the list shows already: what the word
    /// search finds always comes first, and a thread shows once.
    func relatedSection(besides sections: [Section]) -> [Section] {
        guard !related.isEmpty else { return [] }
        let listed = Set(sections.lazy.flatMap(\.threads).map(\.id))
        let threads = related.filter { !listed.contains($0.id) && isShown($0) }
        guard !threads.isEmpty else { return [] }
        return [
            Section(
                id: .related,
                title: String(
                    localized: "Found by Apple Intelligence", table: "Search", bundle: .module,
                    comment:
                        "Header of the search results Apple Intelligence found by meaning, below those holding the words typed"
                ),
                threads: threads)
        ]
    }

    func followRelated() async {
        guard let relatedThreads else { return }
        do {
            for try await related in relatedThreads() {
                self.related = related
                regroup()
            }
        } catch {
            // The search's own results stand alone.
            self.related = []
            regroup()
        }
    }
}

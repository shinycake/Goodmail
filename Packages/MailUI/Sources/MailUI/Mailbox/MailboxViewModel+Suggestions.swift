import MailCore
import OSLog

/// What the top of the Inbox offers of its batch suggestions: one at a time, with how many more wait behind it.
enum SuggestionShelf: Equatable {
    case hidden
    case offering(InboxSuggestion, more: Int)
}

extension MailboxViewModel {
    /// The suggestion the list leads with, if it shows one: only in the Inbox's Primary or unsplit list, unfiltered,
    /// with rows to show and nothing picked in Select mode, so it never stands over an empty list or a pick.
    var shelf: SuggestionShelf {
        guard suggestionsFeed != nil, let first = offeredSuggestions.first, (category ?? .primary) == .primary,
            !filter.isOn, !sections.isEmpty
        else { return .hidden }
        if case .several = selection { return .hidden }
        return .offering(first, more: offeredSuggestions.count - 1)
    }

    func followSuggestions() async {
        guard let suggestionsFeed else { return }
        do {
            for try await offered in suggestionsFeed.suggestions() { offeredSuggestions = offered }
        } catch {
            Logger(subsystem: "com.idanbirman.goodmail", category: "mailbox")
                .error("The Inbox suggestions stopped: \(error, privacy: .private)")
        }
    }

    /// Does `action`, one `suggestion` offers, to the conversations of it the reader left `included`, with the usual
    /// Undo, and puts all of them aside, so neither those left out nor an Undo brings the suggestion back.
    func act(
        _ action: InboxSuggestion.Action, on suggestion: InboxSuggestion, including included: Set<ThreadSummary.ID>
    ) {
        let chosen = suggestion.members.filter { included.contains($0.id) }
        guard !chosen.isEmpty, suggestion.actions.contains(action) else { return }
        if action == .unsubscribeAndArchive { suggestionsFeed?.unsubscribe(chosen) }
        perform(action.threadAction, on: chosen.map(\.id))
        suggestionsFeed?.putAside(suggestion.members)
    }

    /// Puts `suggestion`'s conversations aside without touching them: the next one takes its place.
    func notNow(_ suggestion: InboxSuggestion) {
        suggestionsFeed?.putAside(suggestion.members)
    }
}

import Foundation
import MailCore
import OSLog

/// What the top of the Inbox shows of its batch suggestions: one at a time, with how many more wait behind it, or,
/// once the store has answered with none, that there's nothing to clear out, so the place stays (Idan: "show always").
enum SuggestionShelf: Equatable {
    case hidden
    case clear
    case offering(InboxSuggestion, more: Int)
}

extension MailboxViewModel {
    /// What the list leads with: only in the Inbox's Primary or unsplit list, with the suggestions on, unfiltered,
    /// with rows to show and nothing picked in Select mode, so it never stands over an empty list or a pick.
    var shelf: SuggestionShelf {
        guard suggestionsFeed != nil, InboxSuggestionChoice.isOn, let offered = offeredSuggestions,
            (category ?? .primary) == .primary, !filter.isOn, !sections.isEmpty
        else { return .hidden }
        if case .several = selection { return .hidden }
        guard let first = offered.first else { return .clear }
        return .offering(first, more: offered.count - 1)
    }

    /// Does `action`, one `suggestion` offers, to the conversations of it the reader left `included`, with the usual
    /// Undo, and puts all of them aside, so neither those left out nor an Undo brings the suggestion back.
    func act(
        _ action: InboxSuggestion.Action, on suggestion: InboxSuggestion, including included: Set<ThreadSummary.ID>
    ) {
        let chosen = suggestion.members.filter { included.contains($0.id) }
        guard !chosen.isEmpty, suggestion.actions.contains(action) else { return }
        if action == .unsubscribeAndArchive { leaveList(of: chosen) }
        perform(action.threadAction, on: chosen.map(\.id))
        suggestionsFeed?.putAside(suggestion.members)
    }

    /// Puts `suggestion`'s conversations aside without touching them: the next one takes its place.
    func notNow(_ suggestion: InboxSuggestion) {
        suggestionsFeed?.putAside(suggestion.members)
    }

    /// Leaves the mailing list of the newest of `threads` that names one, as Unsubscribe in a conversation does: a
    /// list left is remembered, a page to finish on opens, and a failure says so.
    private func leaveList(of threads: [ThreadSummary]) {
        guard let feed = suggestionsFeed else { return }
        leavingList = Task { [weak self, previous = leavingList] in
            await previous?.value
            await self?.leaveList(of: threads, with: feed)
        }
    }

    private func leaveList(of threads: [ThreadSummary], with feed: InboxSuggestionsFeed) async {
        var list: Contact?
        do {
            guard let message = try await newestListMessage(of: threads, in: feed),
                let unsubscribe = message.unsubscribe
            else { return }
            list = message.from
            switch try await feed.unsubscribe(unsubscribe, message.id.accountID) {
            case .done: feed.lists.insert(message.from.address, account: message.id.accountID)
            case .openPage(let url): feed.openURL(url)
            }
        } catch is CancellationError {
        } catch {
            guard let list else { return Self.log.error("Couldn't find the list: \(error, privacy: .private)") }
            // After the action's own toast, which would otherwise take the notice's place.
            await actions?.settled()
            actions?.say(
                String(
                    localized: "Couldn’t unsubscribe from \(list.displayName).", table: "Unsubscribe",
                    bundle: .module,
                    comment: "Banner when the unsubscribe request fails; the argument is the list’s sender"))
        }
    }

    /// The newest message kept on this device of `threads` that names a list and that the reader didn't send.
    private func newestListMessage(of threads: [ThreadSummary], in feed: InboxSuggestionsFeed) async throws
        -> Message?
    {
        for thread in threads.sorted(by: { $0.date > $1.date }) {
            let own = accounts[thread.id.accountID]?.email
            let found = try await feed.messages(thread.id).last {
                $0.unsubscribe != nil && $0.from.address.caseInsensitiveCompare(own ?? "") != .orderedSame
            }
            if let found { return found }
        }
        return nil
    }
}

import Foundation
import MailCore

/// What an action does to a thread's messages in one folder, in the order it is done: flags first, so moved and
/// copied messages carry them, then copies, then removals, then moves.
struct FolderSteps: Sendable {
    /// One flag added to messages, or removed from them.
    struct FlagChange: Equatable, Sendable {
        var flag: String
        var add: Bool
        var uids: [UInt32]
    }

    /// Messages copied or moved to `target`, a folder's wire name.
    struct Transfer: Equatable, Sendable {
        var target: String
        var headers: [IMAPMessageHeader]
    }

    /// The folder's wire name.
    var folder: String
    /// The UIDVALIDITY the UIDs are of.
    var uidValidity: UInt32
    var flagChanges: [FlagChange] = []
    var copies: [Transfer] = []
    /// Expunged: the messages the action deletes, as Delete Forever does those in Trash, and the ones that would
    /// move to a folder that already holds the message.
    var removed: [UInt32] = []
    var moves: [Transfer] = []

    var isEmpty: Bool {
        flagChanges.isEmpty && copies.isEmpty && removed.isEmpty && moves.isEmpty
    }
}

extension FolderSteps {
    /// The labels whose folders `action` files these messages in, Archive's as `nil`, each once.
    static func destinations(of action: ThreadAction, for copies: [FolderCopies]) -> [String?] {
        var labels: [String?] = []
        for plan in copies.flatMap({ $0.plans(for: action) }).map(\.plan) {
            for label in plan.copyLabels + plan.moveLabels where !labels.contains(label) { labels.append(label) }
        }
        return labels
    }

    /// The second pass of `perform`: what `action` does in each folder, settled for the whole thread before
    /// anything changes, so an action that can't be done has changed nothing.
    ///
    /// A folder never gets a second copy of a message. A copy isn't filed where the folder already holds the
    /// message, and a message that would move there is removed instead. Messages are matched by Message-ID
    /// (`FolderCopies.matchID(of:)`), and what a folder holds is what the server showed (`copies`) and what the steps
    /// before file there.
    ///
    /// Throws `ProviderError.rejected` when a label the action files under has no folder in `folders`, and for a
    /// Delete Forever that finds nothing in Trash to delete.
    static func steps(
        of action: ThreadAction, for copies: [FolderCopies], filedIn folders: Folders
    ) throws -> [FolderSteps] {
        var held = Dictionary(copies.map { ($0.folder, Set($0.headers.compactMap($0.matchID))) }) { $0.union($1) }
        let all = try copies.map { source in
            let plans = source.plans(for: action)
            /// The messages bound for each folder, in the order of the folders' names.
            func transfers(_ labels: (CopyPlan) -> [String?]) throws -> [Transfer] {
                let bound = try plans.flatMap { header, plan in
                    try labels(plan).map { label in
                        guard let folder = folders.folder(for: label) else { throw ProviderError.rejected }
                        return (target: folder.wireName, header: header)
                    }
                }
                return Dictionary(grouping: bound, by: \.target).sorted { $0.key < $1.key }.map {
                    Transfer(target: $0.key, headers: $0.value.map(\.header))
                }
            }
            var steps = FolderSteps(folder: source.folder, uidValidity: source.uidValidity)
            for flag in [CopyPlan.seen, CopyPlan.flagged] {
                let added = plans.filter { $0.plan.addFlags.contains(flag) }.map(\.header.uid)
                let removed = plans.filter { $0.plan.removeFlags.contains(flag) }.map(\.header.uid)
                steps.flagChanges += [
                    FlagChange(flag: flag, add: true, uids: added), FlagChange(flag: flag, add: false, uids: removed),
                ].filter { !$0.uids.isEmpty }
            }
            steps.removed = plans.filter { $0.plan.placement == .expunge }.map(\.header.uid)
            /// Whether `target` already holds this message.
            func holds(_ target: String, _ header: IMAPMessageHeader) -> Bool {
                source.matchID(of: header).map { held[target]?.contains($0) ?? false } ?? false
            }
            for copy in try transfers(\.copyLabels) {
                let new = copy.headers.filter { !holds(copy.target, $0) }
                if !new.isEmpty { steps.copies.append(Transfer(target: copy.target, headers: new)) }
                held[copy.target, default: []].formUnion(new.compactMap(source.matchID))
            }
            for move in try transfers(\.moveLabels) {
                let new = move.headers.filter { !holds(move.target, $0) }
                steps.removed += move.headers.filter { holds(move.target, $0) }.map(\.uid)
                if !new.isEmpty { steps.moves.append(Transfer(target: move.target, headers: new)) }
                held[move.target, default: []].formUnion(new.compactMap(source.matchID))
            }
            return steps
        }
        // Delete Forever moves nothing, so what it removes is what it deletes.
        if action == .deleteForever, all.allSatisfy(\.removed.isEmpty) { throw ProviderError.rejected }
        return all
    }
}

extension FolderCopies {
    /// The Message-ID that says a message elsewhere is this one: none for a message without one, and none for a
    /// draft. Two versions of a draft, saved one after the other, can share a Message-ID and differ in everything
    /// else, and the message sent from a draft can carry its Message-ID too. Taking one for the other would remove
    /// the newer text for good, so a draft is never matched: it is one by its flag, or by being in Drafts, since not
    /// every client that saves a draft flags it.
    fileprivate func matchID(of header: IMAPMessageHeader) -> String? {
        label == SystemLabel.draft || header.flags.contains(#"\Draft"#) ? nil : header.messageID
    }

    /// What `action` does to each message here.
    fileprivate func plans(for action: ThreadAction) -> [(header: IMAPMessageHeader, plan: CopyPlan)] {
        headers.map { (header: $0, plan: CopyPlan(action: action, folderLabel: label, flags: $0.flags)) }
    }
}

extension CopyPlan {
    /// The labels whose folders get a copy, and the one the message moves to, when it moves.
    fileprivate var copyLabels: [String?] { copies }
    fileprivate var moveLabels: [String?] {
        if case .move(let label) = placement { [label] } else { [] }
    }
}

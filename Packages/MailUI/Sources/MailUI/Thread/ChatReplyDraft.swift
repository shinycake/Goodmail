import Foundation
import MailCore

/// The reply being typed in a chat's field, as Drafts knows it. It is one draft from its first word until it is sent,
/// opened in the composer or left with the reader, so a version kept as the app leaves the screen is replaced by the
/// next one kept, and by the reply itself once it is sent, rather than staying in Drafts beside it.
nonisolated enum ChatReplyDraft: Equatable {
    /// Nothing of the reply is in Drafts.
    case typed(Draft.ID)
    /// This version of it was kept in Drafts, which whatever becomes of the reply replaces or removes.
    case kept(Draft)

    /// What keeping the field as it is asks of Drafts.
    enum Keeping: Equatable {
        /// Save this version, in place of any kept before.
        case save(Draft)
        /// Take back the version kept: the field was emptied since.
        case remove(Draft)
    }

    /// A reply not started, with a draft of its own.
    init() {
        self = .typed(Draft.ID())
    }

    /// The draft every version of this reply is.
    var id: Draft.ID {
        switch self {
        case .typed(let id): id
        case .kept(let draft): draft.id
        }
    }

    /// The field is kept as it is: `unsent` is the reply in it, made as this reply's draft (`id`), or `nil` for an
    /// empty field. Returns what that asks of Drafts, or `nil` when there is nothing to do: the field is empty and
    /// nothing was kept, or the reply is as it was last kept, since saving it again would upload it once more for
    /// every time the app leaves the screen. A version taken back ends the reply: what is typed next is another
    /// draft, clear of the removal on its way.
    mutating func keep(_ unsent: Draft?) -> Keeping? {
        switch (self, unsent) {
        case (.kept(let kept), let unsent?) where unsent == kept:
            return nil
        case (_, let unsent?):
            self = .kept(unsent)
            return .save(unsent)
        case (.kept(let kept), nil):
            self = ChatReplyDraft()
            return .remove(kept)
        case (.typed, nil):
            return nil
        }
    }

    /// The reply was sent, moved to the composer or left with the reader: what is typed next is another draft.
    mutating func end() {
        self = ChatReplyDraft()
    }
}

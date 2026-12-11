import Foundation
import Testing

@testable import MailCore

/// The batch actions the Inbox offers on mail the reader is done with.
struct InboxSuggestionsTests {
    static let now = Date(timeIntervalSince1970: 2_000_000_000)
    static let hour: TimeInterval = 3600
    static let day: TimeInterval = 24 * hour

    static func thread(
        _ id: String, from sender: String = "news@shop.example", name: String? = nil, ago: TimeInterval = 2 * day,
        unread: Bool = false, labels: Set<String> = [SystemLabel.inbox]
    ) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: id), subject: id, snippet: "",
            sender: Contact(name: name, address: sender), date: now - ago, isUnread: unread, messageCount: 1,
            labelIDs: unread ? labels.union([SystemLabel.unread]) : labels)
    }

    static func triaged(
        _ thread: ThreadSummary, _ facts: Triage.Facts = Triage.Facts(origin: .bulk),
        _ reading: Triage.Reading = .pending, kept: Bool = false
    ) -> InboxSuggestions.Triaged {
        InboxSuggestions.Triaged(thread: thread, triage: Triage(facts: facts, reading: reading), isKept: kept)
    }

    static func suggest(_ triaged: [InboxSuggestions.Triaged], limit: Int = InboxSuggestions.limit)
        -> [InboxSuggestion]
    {
        InboxSuggestions.suggest(from: triaged, now: now, limit: limit)
    }

    static func newsletters(_ count: Int, ago: TimeInterval = 2 * day) -> [InboxSuggestions.Triaged] {
        (0..<count).map { triaged(thread("n\($0)", from: "list\($0)@example.com", ago: ago)) }
    }

    // MARK: - Rules alone

    @Test func readNewslettersADayOldAreOfferedForArchiveEvenOne() {
        #expect(Self.suggest(Self.newsletters(1)).first?.members.count == 1)
        let offered = Self.suggest(Self.newsletters(3))
        #expect(offered.map(\.kind) == [.newsletters])
        #expect(offered.first?.action == .archive)
        #expect(offered.first?.chooser == .rules)
        #expect(offered.first?.members.count == 3)
    }

    @Test func newslettersLessThanADayOldOrUnreadWait() {
        let fresh = Self.newsletters(3, ago: Self.day - 1)
        #expect(Self.suggest(fresh).isEmpty)
        let unread = (0..<3).map { Self.triaged(Self.thread("u\($0)", from: "l\($0)@x.com", unread: true)) }
        #expect(Self.suggest(unread).isEmpty)
    }

    @Test func personalMailIsNeverANewsletter() {
        let personal = (0..<3).map {
            Self.triaged(Self.thread("p\($0)", from: "p\($0)@x.com"), Triage.Facts(origin: .personal))
        }
        #expect(Self.suggest(personal).isEmpty)
    }

    @Test func expiredCodesAreOfferedForDeleteAndLeadTheRest() {
        let codes = (0..<2).map {
            Self.triaged(
                Self.thread("c\($0)", from: "noreply@acct.example", ago: Self.hour),
                Triage.Facts(origin: .personal, hasCode: true),
                .skipped)
        }
        let offered = Self.suggest(Self.newsletters(5) + codes)
        #expect(offered.map(\.kind) == [.signInCodes, .newsletters])
        #expect(offered.first?.action == .delete)
    }

    @Test func aCodeLessThanAnHourOldMayStillBeNeeded() {
        let codes = (0..<2).map {
            Self.triaged(
                Self.thread("c\($0)", ago: Self.hour - 1), Triage.Facts(origin: .personal, hasCode: true), .skipped)
        }
        #expect(Self.suggest(codes).isEmpty)
    }

    @Test func bookingsOverForADayAreOffered() {
        let over = (0..<2).map {
            Self.triaged(
                Self.thread("b\($0)", ago: 10 * Self.day),
                Triage.Facts(origin: .bulk, bookingEnds: Self.now - Self.day))
        }
        let coming = Self.triaged(
            Self.thread("soon", ago: 10 * Self.day),
            Triage.Facts(origin: .personal, bookingEnds: Self.now - Self.day + 1))
        let offered = Self.suggest(over + [coming])
        #expect(offered.map(\.kind) == [.pastBookings])
        #expect(offered.first?.members.map(\.id.threadID).sorted() == ["b0", "b1"])
    }

    @Test func gmailPromotionsAWeekOldAreOfferedReadOrNot() {
        let promotions = (0..<3).map {
            Self.triaged(
                Self.thread(
                    "p\($0)", from: "p\($0)@x.com", ago: 7 * Self.day, unread: $0 == 0,
                    labels: [SystemLabel.inbox, InboxCategory.promotions.labelID]))
        }
        #expect(Self.suggest(promotions).map(\.kind) == [.promotions])
    }

    @Test func twoOrMoreFromOneSenderMakeAPile() {
        let pile = (0..<2).map {
            Self.triaged(Self.thread("s\($0)", from: "Digest@LinkedIn.com", unread: true))
        }
        let offered = Self.suggest(pile)
        #expect(offered.map(\.kind) == [.sender("digest@linkedin.com")])
        #expect(Self.suggest(Array(pile.dropFirst())).isEmpty)
    }

    @Test func aConversationJoinsOnlyTheFirstKindItFits() {
        // Read, so newsletters take them before the pile could.
        let read = (0..<5).map { Self.triaged(Self.thread("s\($0)", from: "one@list.com")) }
        #expect(Self.suggest(read).map(\.kind) == [.newsletters])
    }

    // MARK: - Kept out

    @Test(arguments: [
        "kept", "starred", "readerWrote", "needsReader", "noTriage",
    ])
    func whatTheReaderKeepsOrStillNeedsNeverJoins(_ reason: String) {
        var items: [InboxSuggestions.Triaged] = []
        let thread = Self.thread(
            "x", from: "x@list.com",
            labels: reason == "starred" ? [SystemLabel.inbox, SystemLabel.starred] : [SystemLabel.inbox])
        switch reason {
        case "kept": items.append(Self.triaged(thread, kept: true))
        case "readerWrote": items.append(Self.triaged(thread, Triage.Facts(origin: .bulk, readerWrote: true)))
        case "needsReader":
            items.append(Self.triaged(thread, Triage.Facts(origin: .bulk), .answered(.newsletter, .needsReader)))
        case "noTriage": items.append(InboxSuggestions.Triaged(thread: thread, triage: nil))
        default: items.append(Self.triaged(thread))
        }
        #expect(Self.suggest(items).isEmpty)
    }

    // MARK: - Apple's model

    @Test func deliveredParcelsAndOldReceiptsComeFromTheModelOnly() {
        let delivered = (0..<2).map {
            Self.triaged(
                Self.thread("d\($0)", from: "ship@ups.example", ago: 2 * Self.day), Triage.Facts(origin: .personal),
                .answered(.shipping, .finished))
        }
        let receipts = (0..<3).map {
            Self.triaged(
                Self.thread("r\($0)", from: "r\($0)@shop.example", ago: 3 * Self.day), Triage.Facts(origin: .personal),
                .answered(.receipt, .informational))
        }
        let offered = Self.suggest(delivered + receipts)
        #expect(Set(offered.map(\.kind)) == [.deliveries, .receipts])
        #expect(offered.allSatisfy { $0.chooser == .appleIntelligence && $0.action == .archive })
    }

    @Test func aParcelOnItsWayIsntOffered() {
        let coming = (0..<2).map {
            Self.triaged(
                Self.thread("d\($0)", ago: 3 * Self.day), Triage.Facts(origin: .bulk),
                .answered(.shipping, .informational))
        }
        #expect(!Self.suggest(coming).contains { $0.kind == .deliveries })
    }

    @Test func theModelCanSayNoToAnUnsubscribeLink() {
        let receiptsTooNew = (0..<3).map {
            Self.triaged(
                Self.thread("r\($0)", from: "r\($0)@shop.example", ago: 2 * Self.day, unread: true),
                Triage.Facts(origin: .bulk), .answered(.receipt, .informational))
        }
        // Unread receipts wait; the model saying "receipt" keeps them out of newsletters and piles alike.
        #expect(Self.suggest(receiptsTooNew).isEmpty)
    }

    @Test func newslettersTheModelAgreesWithAreMarkedAsItsChoice() {
        var items = Self.newsletters(2)
        items.append(
            Self.triaged(
                Self.thread("m", from: "m@list.com"), Triage.Facts(origin: .bulk),
                .answered(.newsletter, .informational)))
        #expect(Self.suggest(items).first?.chooser == .appleIntelligence)
    }

    @Test func theModelNeverMakesADelete() {
        let codesByModel = (0..<3).map {
            Self.triaged(
                Self.thread("c\($0)", ago: 2 * Self.hour), Triage.Facts(origin: .personal),
                .answered(.signInCode, .finished))
        }
        #expect(!Self.suggest(codesByModel).contains { $0.action == .delete })
    }

    // MARK: - What shows

    @Test func atMostTheLimitShowBiggestFirst() {
        let pile = (0..<6).map { Self.triaged(Self.thread("s\($0)", from: "big@list.com", unread: true)) }
        let other = (0..<5).map { Self.triaged(Self.thread("o\($0)", from: "other@list.com", unread: true)) }
        let offered = Self.suggest(Self.newsletters(3) + pile + other, limit: 2)
        #expect(offered.map(\.kind) == [.sender("big@list.com"), .sender("other@list.com")])
    }

    @Test func membersAreNewestFirstAndSendersAreNamedByCount() {
        let items = [
            Self.triaged(Self.thread("a", from: "a@list.com", name: "Alpha", ago: 3 * Self.day)),
            Self.triaged(Self.thread("b", from: "b@list.com", name: "Beta", ago: 2 * Self.day)),
            Self.triaged(Self.thread("b2", from: "b@list.com", name: "Beta", ago: 4 * Self.day)),
            Self.triaged(Self.thread("c", from: "c@list.com", name: "Gamma", ago: 5 * Self.day)),
        ]
        let offered = Self.suggest(items)
        #expect(offered.first?.members.map(\.id.threadID) == ["b", "a", "b2", "c"])
        let senders = offered.first?.leadingSenders()
        #expect(senders?.names == ["Beta", "Alpha"])
        #expect(senders?.others == 1)
    }
}

extension InboxSuggestionsTests {
    @Test func theReaderCanPickAnotherActionTheSuggestedOneFirst() {
        let codes = InboxSuggestion(
            kind: .signInCodes, members: [Self.thread("c", unread: true)], chooser: .rules)
        #expect(codes.actions == [.delete, .archive, .markRead])
        let pile = InboxSuggestion(
            kind: .sender("a@list.com"), members: [Self.thread("p")], chooser: .rules, canUnsubscribe: true)
        #expect(pile.actions == [.archive, .unsubscribeAndArchive, .delete])
    }
}

extension InboxSuggestionsTests {
    @Test func aCodeTheModelReadsAsSomethingElseIsntOfferedForDelete() {
        let codes = (0..<2).map {
            Self.triaged(
                Self.thread("c\($0)", ago: 2 * Self.hour), Triage.Facts(origin: .personal, hasCode: true),
                .answered(.receipt, .informational))
        }
        #expect(!Self.suggest(codes).contains { $0.kind == .signInCodes })
    }

    @Test func pilesOfOneSizeShowInTheSameOrderEveryTime() {
        let piles = ["c@list.com", "a@list.com", "b@list.com"].flatMap { address in
            (0..<5).map { Self.triaged(Self.thread("\(address)\($0)", from: address, unread: true)) }
        }
        let offered = Self.suggest(piles.shuffled(), limit: 2)
        #expect(offered.map(\.kind) == [.sender("a@list.com"), .sender("b@list.com")])
    }

    @Test func onlyAPileWithAnUnsubscribeLinkOffersUnsubscribe() {
        let listed = (0..<5).map { Self.triaged(Self.thread("l\($0)", from: "l@list.com", unread: true)) }
        #expect(Self.suggest(listed).first?.actions.contains(.unsubscribeAndArchive) == true)
        let alerts = (0..<5).map {
            Self.triaged(
                Self.thread("n\($0)", from: "alerts@bank.example", unread: true),
                Triage.Facts(origin: .personal, isAutomated: true), .answered(.notification, .informational))
        }
        let offered = Self.suggest(alerts)
        #expect(offered.first?.kind == .sender("alerts@bank.example"))
        #expect(offered.first?.actions.contains(.unsubscribeAndArchive) == false)
    }

    // MARK: - Without the model

    @Test func aServicesNoticeWithNoLinkIsANotification() {
        let alert = Self.triaged(
            Self.thread("gh", from: "notifications@github.com"), Triage.Facts(origin: .personal, isAutomated: true))
        let offered = Self.suggest([alert])
        #expect(offered.map(\.kind) == [.notifications])
        #expect(offered.first?.chooser == .rules)
        let person = Self.triaged(Self.thread("dana", from: "dana@example.com"), Triage.Facts(origin: .personal))
        #expect(Self.suggest([person]).isEmpty, "a person's mail is never suggested")
    }

    @Test func aListsInvoiceIsAReceiptNotANewsletter() {
        let invoice = Self.triaged(
            Self.thread("vet", from: "billing@vet.example"),
            Triage.Facts(origin: .bulk, isAutomated: true, subjectSays: .receipt))
        #expect(Self.suggest([invoice]).map(\.kind) == [.receipts])
    }

    @Test func aPersonsMailIsNeverSuggestedByItsSubjectOrGmailsLabel() {
        let facts = [
            Triage.Facts(origin: .personal, subjectSays: .delivered),
            Triage.Facts(origin: .personal, subjectSays: .receipt),
            Triage.Facts(origin: .personal),
        ]
        let labels: Set<String> = [
            SystemLabel.inbox, InboxCategory.promotions.labelID, InboxCategory.social.labelID,
            InboxCategory.updates.labelID,
        ]
        let mail = facts.enumerated().map {
            Self.triaged(
                Self.thread("p\($0.offset)", from: "dana@example.com", ago: 40 * Self.day, labels: labels), $0.element)
        }
        #expect(Self.suggest(mail).isEmpty)
    }

    @Test func whatTheModelCallsAPersonsOrOtherStaysOutOfPiles() {
        let other = (0..<3).map {
            Self.triaged(
                Self.thread("o\($0)", from: "news@shop.example", ago: 9 * Self.day, unread: true),
                Triage.Facts(origin: .bulk), .answered(.other, .informational))
        }
        #expect(Self.suggest(other).isEmpty)
    }

    @Test func aListsMailIsANewsletterNotANotification() {
        let list = Self.triaged(
            Self.thread("sub", from: "newsletter@substack.example"), Triage.Facts(origin: .bulk, isAutomated: true))
        #expect(Self.suggest([list]).map(\.kind) == [.newsletters])
    }

    @Test func aParcelTheSubjectSaysCameIsADelivery() {
        let parcel = Self.triaged(
            Self.thread("ups", from: "mcinfo@ups.com", unread: true),
            Triage.Facts(origin: .personal, isAutomated: true, subjectSays: .delivered))
        #expect(Self.suggest([parcel]).map(\.kind) == [.deliveries])
    }

    @Test func gmailsSocialAndServicesNoticesAreOffered() {
        let social = Self.triaged(
            Self.thread(
                "li", from: "jobs@linkedin.com", unread: true,
                labels: [
                    SystemLabel.inbox, InboxCategory.social.labelID,
                ]), Triage.Facts(origin: .bulk))
        let update = Self.triaged(
            Self.thread(
                "bank", from: "alerts@bank.example", labels: [SystemLabel.inbox, InboxCategory.updates.labelID]),
            Triage.Facts(origin: .personal, isAutomated: true))
        #expect(Set(Self.suggest([social, update]).map(\.kind)) == [.social, .notifications])
    }

    @Test func monthOldPromotionsAreOfferedForDeleteYoungerOnesForArchive() {
        let labels: Set<String> = [SystemLabel.inbox, InboxCategory.promotions.labelID]
        let old = Self.triaged(Self.thread("old", from: "a@shop.example", ago: 31 * Self.day, labels: labels))
        let week = Self.triaged(Self.thread("week", from: "b@shop.example", ago: 4 * Self.day, labels: labels))
        let offered = Self.suggest([old, week])
        #expect(offered.first { $0.kind == .stalePromotions }?.action == .delete)
        #expect(offered.first { $0.kind == .promotions }?.members.map(\.id.threadID) == ["week"])
    }

    @Test func listMailLeftUnopenedForAWeekIsOffered() {
        let unopened = Self.triaged(Self.thread("u", from: "news@paper.example", ago: 8 * Self.day, unread: true))
        let fresh = Self.triaged(Self.thread("f", from: "news@other.example", ago: 3 * Self.day, unread: true))
        #expect(Self.suggest([unopened, fresh]).map(\.kind) == [.unopened])
    }
}

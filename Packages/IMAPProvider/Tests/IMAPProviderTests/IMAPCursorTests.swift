import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// A sync's cursor is kept between launches, so one reads back as it was saved: each folder's counters, how its flag
/// changes are found, and the label it gave its messages.
struct IMAPCursorTests {
    /// Inbox on a CONDSTORE server, Notes without, its marks by UID and value, and an Archive, which gives no label.
    /// One mark, as a dictionary's are saved in no set order.
    private static let cursor = IMAPCursor(folders: [
        "INBOX": IMAPCursor.Folder(
            IMAPFolderStatus(uidValidity: 7, uidNext: 32, messageCount: 2, highestModSeq: 100),
            label: "INBOX", tracking: .modSeq(100)),
        "Notes": IMAPCursor.Folder(
            IMAPFolderStatus(uidValidity: 9, uidNext: 13, messageCount: 3, highestModSeq: nil),
            label: "Notes", tracking: .flagMarks([12: [.seen, .flagged]])),
        "Archive": IMAPCursor.Folder(
            IMAPFolderStatus(uidValidity: 4, uidNext: 1, messageCount: 0, highestModSeq: 3),
            label: nil, tracking: .modSeq(3)),
    ])

    private static let saved = #"""
        {"folders":{"Archive":{"highestModSeq":3,"messageCount":0,"uidNext":1,"uidValidity":4},\#
        "INBOX":{"highestModSeq":100,"messageCount":2,"uidNext":32,"uidValidity":7},\#
        "Notes":{"messageCount":3,"uidNext":13,"uidValidity":9}},\#
        "labels":{"INBOX":"INBOX","Notes":"Notes"},"marks":{"Notes":[12,3]}}
        """#

    @Test func aCursorIsSavedWithEachFoldersCountersLabelAndTracking() {
        #expect(Self.cursor.rawValue == Self.saved)
    }

    @Test func aSavedCursorReadsAsItWas() throws {
        #expect(try IMAPCursor(Self.saved) == Self.cursor)
    }

    /// Builds before folders' labels were kept saved the rest in the same shape. What their folders' messages were
    /// stored under is unknown, so such a cursor expires, once: the cursor taken after it has the labels.
    @Test func aCursorSavedWithoutLabelsExpires() {
        let before = #"""
            {"folders":{"INBOX":{"highestModSeq":100,"messageCount":2,"uidNext":32,"uidValidity":7},\#
            "Notes":{"messageCount":3,"uidNext":13,"uidValidity":9}},"marks":{"Notes":[10,1,12,3]}}
            """#
        #expect(throws: ProviderError.cursorExpired) { try IMAPCursor(before) }
        #expect(throws: ProviderError.cursorExpired) { try IMAPCursor("not a cursor") }
    }

    @Test func onlyAFolderTrackedByModSeqCanBeUnchanged() {
        let status = IMAPFolderStatus(uidValidity: 7, uidNext: 13, messageCount: 3, highestModSeq: 5)
        #expect(IMAPCursor.Folder(status, label: "INBOX", tracking: .modSeq(5)).isUnchanged(at: status))
        #expect(!IMAPCursor.Folder(status, label: "INBOX", tracking: .modSeq(4)).isUnchanged(at: status))
        #expect(!IMAPCursor.Folder(status, label: "INBOX", tracking: .flagMarks([:])).isUnchanged(at: status))
    }
}

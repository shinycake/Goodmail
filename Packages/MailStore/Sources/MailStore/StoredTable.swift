import GRDB

/// A table of the store that a stream reads (ADR-048). Each stream of `MailFollowing` names every table its query can
/// ever read, on any branch and through every helper it calls, and is read again when a write touches one of them. A
/// table too many costs a read that changes nothing; a table too few is a screen that stays stale, so when in doubt
/// it is named. `StreamAudit` holds each stream to what it names, in the tests.
///
/// The raw value is the table's name in the schema. A stream that comes to read another table adds its case here.
enum StoredTable: String, CaseIterable, Sendable {
    case account, accountsRevision, addedEvent, badgeSettings, label, message, messageSearch, outgoing, pin, replyWatch,
        smartMailbox,
        snooze, suggestionDismissal, thread, threadGist, threadLabel, threadSearch, threadTriage, vip

    /// The whole table, as what a stream follows.
    var region: Table<Row> { Table(rawValue) }
}

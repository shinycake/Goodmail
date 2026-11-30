import Foundation
import MailCore
import Testing

@testable import MailStore

/// The events the reader added to their calendar from a conversation's chip: kept per conversation until a day after
/// they start, never queued for the service, and shared with the reader's other devices.
struct AddedEventsTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let phone: MailDatabase
    private let mac: MailDatabase
    private let cloud = SharedMemory()
    private let ledgers = [SharedLedger(), SharedLedger()]
    private let account = Account(id: AccountID(rawValue: "g"), email: "me@gmail.com", color: .teal, service: .gmail)
    private let coffee = AddedEvent(start: now.addingTimeInterval(2 * 86400), title: "Coffee", isAllDay: false)

    init() throws {
        phone = try Self.database()
        mac = try Self.database()
        for database in [phone, mac] { try database.save(account) }
    }

    private static func database() throws -> MailDatabase {
        try MailDatabase(
            url: FileManager.default.temporaryDirectory.appending(path: "AddedEvents-\(UUID().uuidString)")
                .appending(path: "mail.sqlite"))
    }

    private func id(_ threadID: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: threadID)
    }

    private func added(_ database: MailDatabase, in threadID: String) async throws -> [AddedEvent] {
        var events = database.addedEvents(inThread: id(threadID)).makeAsyncIterator()
        return try await events.next() ?? []
    }

    private func sync(_ database: MailDatabase, at date: Date) async throws {
        _ = try await SettingsSync(
            cloud: cloud, ledger: ledgers[database === phone ? 0 : 1],
            families: OffMainDatabase(database).syncedMailState, now: { date }
        ).sync()
    }

    @Test func anAddedEventIsKeptForItsConversationAlone() async throws {
        try await MailCommands(store: phone, replay: { _ in }, now: { Self.now }).added(coffee, to: id("t1"))
        #expect(try await added(phone, in: "t1") == [coffee])
        #expect(try await added(phone, in: "t2").isEmpty)
        #expect(try phone.pendingIntents(for: account.id).isEmpty, "the service has no such thing")
    }

    @Test func addingTheSameEventTwiceKeepsItOnce() async throws {
        try phone.add(coffee, to: id("t1"), now: Self.now)
        try phone.add(coffee, to: id("t1"), now: Self.now)
        #expect(try await added(phone, in: "t1") == [coffee])
    }

    @Test func anEventGoesADayAfterItStarts() async throws {
        let lunch = AddedEvent(start: Self.now, title: "Lunch", isAllDay: false)
        try phone.add(lunch, to: id("t1"), now: Self.now)
        try phone.add(coffee, to: id("t2"), now: Self.now.addingTimeInterval(86400))
        #expect(try await added(phone, in: "t1") == [lunch], "a day after isn't over a day yet")
        try phone.add(coffee, to: id("t2"), now: Self.now.addingTimeInterval(86401))
        #expect(try await added(phone, in: "t1").isEmpty)
        #expect(try await added(phone, in: "t2") == [coffee])
    }

    @Test func removingTheAccountForgetsItsEvents() async throws {
        try phone.add(coffee, to: id("t1"), now: Self.now)
        try phone.removeAccount(account.id)
        #expect(try await added(phone, in: "t1").isEmpty)
    }

    @Test func anEventAddedOnOneDeviceShowsOnTheOther() async throws {
        let dinner = AddedEvent(start: Self.now.addingTimeInterval(3 * 86400), title: "ארוחת ערב", isAllDay: true)
        try phone.add(coffee, to: id("t1"), now: Self.now)
        try phone.add(dinner, to: id("t1"), now: Self.now)
        try await sync(phone, at: Self.now)
        try await sync(mac, at: Self.now.addingTimeInterval(1))
        #expect(try await added(mac, in: "t1") == [coffee, dinner])

        // Both gone on the phone once they're over, and so on the Mac.
        try phone.add(coffee, to: id("t2"), now: Self.now.addingTimeInterval(5 * 86400))
        try await sync(phone, at: Self.now.addingTimeInterval(2))
        try await sync(mac, at: Self.now.addingTimeInterval(3))
        #expect(try await added(mac, in: "t1").isEmpty)
    }

    @Test func twoDevicesAddingToOneConversationKeepBoth() async throws {
        let dinner = AddedEvent(start: Self.now.addingTimeInterval(3 * 86400), title: "Dinner", isAllDay: false)
        try phone.add(coffee, to: id("a/b"), now: Self.now)
        try mac.add(dinner, to: id("a/b"), now: Self.now)
        try await sync(phone, at: Self.now)
        try await sync(mac, at: Self.now.addingTimeInterval(1))
        try await sync(phone, at: Self.now.addingTimeInterval(2))
        #expect(try await added(phone, in: "a/b") == [coffee, dinner])
        #expect(try await added(mac, in: "a/b") == [coffee, dinner])
    }

    @Test func anEventsNameReadsBackAsItsThreadAndStart() throws {
        let thread = id("thread/with/slashes")
        let named = try #require(SyncedAddedEvents.event(named: SyncedAddedEvents.element(coffee, in: thread)))
        #expect(named.thread == thread)
        #expect(coffee.starts(at: named.start))
        #expect(SyncedAddedEvents.event(named: "g/t1") == nil, "a pin's name is no event")
    }
}

import Foundation
import MailCore

/// One IMAP session (RFC 3501 §3): log in, open a mailbox, read it. Commands run one at a time, in call order.
actor IMAPConnection {
    /// Where the session stands. Each command checks it, and only `run(_:)` changes it.
    enum State: Equatable, Sendable {
        case notAuthenticated
        case authenticated
        case selected(IMAPSelection)
        /// Waiting in IDLE for the server to report changes (RFC 2177).
        case idling(IMAPSelection)
        /// DONE is sent; the server's answer ends the IDLE.
        case endingIdle(IMAPSelection)
        case closed
    }

    /// Why an IDLE ended.
    enum IdleEnd: Equatable, Sendable {
        /// The server reported a change in the mailbox: a message arrived or went, or flags changed.
        case changed
        /// The time to wait passed with no change, so the IDLE can start again before the server drops it.
        case renewal
    }

    /// What the server supports, upper-cased. A list holds only until STARTTLS and login, so it can be unknown
    /// again; `has(_:)` then asks, and nothing reads not knowing as not supported.
    enum Capabilities: Equatable, Sendable {
        case unknown
        case known(Set<String>)
    }

    private(set) var state: State
    private(set) var capabilities = Capabilities.unknown
    /// Extensions `enable(_:)` turned on, such as QRESYNC.
    private(set) var enabled: Set<String> = []
    private let transport: any MailTransport
    private var framer = IMAPFramer()
    private var nextTag = 1
    private var queue = SerialQueue()

    /// Reads the server's greeting, then with `.startTLS` turns on TLS before anything else is said (RFC 2595
    /// §3.1). Throws `IMAPError.insecure` when the server won't, or has already logged the connection in while
    /// it was plain. A connection that fails to open is closed.
    init(transport: any MailTransport, security: MailServer.Security) async throws {
        self.transport = transport
        state = .closed
        do {
            guard case .status(let greeting) = try await nextResponse() else { throw IMAPError.closed }
            switch greeting.condition {
            case .ok: state = .notAuthenticated
            case .preauth: state = .authenticated
            case .bye, .no, .bad: throw IMAPError.closed
            }
            remember(capabilitiesIn: greeting)
            if security == .startTLS { try await startTLS() }
        } catch {
            await close()
            throw error
        }
    }

    /// Closes the connection without logging out, as when it's being replaced or its socket failed. Commands then
    /// throw `IMAPError.closed`.
    func close() async {
        state = .closed
        await transport.close()
    }

    private func startTLS() async throws {
        guard state == .notAuthenticated, try await has("STARTTLS") else { throw IMAPError.insecure }
        _ = try await run(.startTLS)
        try await transport.startTLS()
        // Nothing the server said before TLS can be trusted (RFC 2595 §3.1): bytes that came after its OK are
        // dropped, and the session asks for the capabilities again.
        framer = IMAPFramer()
        capabilities = .unknown
    }

    func login(user: String, password: String) async throws {
        try await exclusively { connection in
            guard connection.state == .notAuthenticated else { throw IMAPError.wrongState }
            do {
                _ = try await connection.run(.login(user: user, password: password))
                // Capabilities change at login (RFC 3501 §6.2.3), and iCloud's login reply lists only the
                // AUTH= ones, so the session asks again.
                connection.capabilities = .unknown
            } catch IMAPError.refused(let status) where status.code("UNAVAILABLE") == nil {
                // A NO to LOGIN is a refused user name or password (RFC 3501 §6.2.3), with or without iCloud's
                // AUTHENTICATIONFAILED code; only UNAVAILABLE says the server can't check them now (RFC 5530).
                throw IMAPError.authenticationFailed
            }
            connection.state = .authenticated
        }
    }

    func mailboxes() async throws -> [IMAPMailbox] {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            return try await connection.run(.list).data.compactMap(IMAPMailbox.init(listResponse:))
        }
    }

    /// Makes a mailbox, by its name on the wire.
    func create(_ mailbox: String) async throws {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            _ = try await connection.run(.create(mailbox))
        }
    }

    /// Subscribes the account to a mailbox, by its name on the wire.
    func subscribe(to mailbox: String) async throws {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            _ = try await connection.run(.subscribe(mailbox))
        }
    }

    /// Renames a mailbox, and with it every mailbox under it. Whichever is selected may then be known by a name
    /// that is no longer its own, so none counts as selected after.
    func rename(_ mailbox: String, to name: String) async throws {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            connection.state = .authenticated
            _ = try await connection.run(.rename(mailbox, to: name))
        }
    }

    /// Deletes a mailbox. Deleting the selected one leaves none selected.
    func delete(_ mailbox: String) async throws {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            if case .selected(let selection) = connection.state, selection.mailbox == mailbox {
                connection.state = .authenticated
            }
            _ = try await connection.run(.delete(mailbox))
        }
    }

    /// Opens `mailbox`, by its name on the wire, for searching and fetching.
    @discardableResult
    func select(_ mailbox: String) async throws -> IMAPSelection {
        try await exclusively { connection in try await connection.open(mailbox) }
    }

    /// `mailbox` as it is open, when it is the one selected, and opened when it isn't.
    func selection(of mailbox: String) async throws -> IMAPSelection {
        try await exclusively { connection in
            if case .selected(let selection) = connection.state, selection.mailbox == mailbox { return selection }
            return try await connection.open(mailbox)
        }
    }

    private func open(_ mailbox: String) async throws -> IMAPSelection {
        try requireAuthenticated()
        // A failed SELECT leaves no mailbox selected (RFC 3501 §6.3.1).
        state = .authenticated
        let selection = try IMAPSelection(mailbox: mailbox, reply: try await run(.select(mailbox)))
        state = .selected(selection)
        return selection
    }

    /// Whether the server supports `capability`, such as IDLE.
    func supports(_ capability: String) async throws -> Bool {
        try await exclusively { connection in try await connection.has(capability) }
    }

    /// The one way to read a capability: when the list isn't known, the server is asked first, so a command that
    /// depends on one never guesses.
    private func has(_ capability: String) async throws -> Bool {
        let names: Set<String>
        switch capabilities {
        case .known(let known):
            names = known
        case .unknown:
            let reply = try await run(.capability)
            // The list comes as `* CAPABILITY …`, or only in the OK's code. A server that gives neither can't be
            // relied on for any of it.
            let line = reply.data.last { $0.first?.atom?.uppercased() == "CAPABILITY" }.map { $0.dropFirst() }
            guard let listed = line.map(Array.init) ?? reply.completion.code("CAPABILITY") else {
                throw IMAPError.capabilitiesUnknown
            }
            names = Set(listed.compactMap { $0.atom?.uppercased() })
            capabilities = .known(names)
        }
        return names.contains(capability.uppercased())
    }

    /// Turns on `capability` for the rest of the session (RFC 5161).
    func enable(_ capability: String) async throws {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            _ = try await connection.run(.enable(capability))
            // A server ignores what it doesn't support and still says OK (RFC 5161 §3.1). iCloud also leaves out
            // the `* ENABLED` line, so an advertised capability counts as on once ENABLE succeeds.
            if try await connection.has(capability) { connection.enabled.insert(capability.uppercased()) }
        }
    }

    /// A mailbox's counters, without selecting it.
    func status(of mailbox: String) async throws -> IMAPFolderStatus {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            let modSeq = try await connection.has("CONDSTORE")
            let reply = try await connection.run(.status(mailbox, modSeq: modSeq))
            guard let status = reply.data.lazy.compactMap(IMAPFolderStatus.init(statusResponse:)).first else {
                throw IMAPError.invalid(reply.completion)
            }
            return status
        }
    }

    /// The UIDs of the selected mailbox's messages that match `search`, ascending.
    func searchUIDs(_ search: IMAPSearch) async throws -> [UInt32] {
        try await exclusively { connection in
            try connection.requireSelected()
            let found = try await connection.run(.uidSearch(search)).data.flatMap { values -> [UInt32] in
                guard values.first?.atom?.uppercased() == "SEARCH" else { return [] }
                return values.dropFirst().compactMap(\.number)
            }
            // `n:*` always matches the last message, even when its UID is below n (RFC 3501 §6.4.8).
            return found.filter { search.uids?.contains($0) ?? true }.sorted()
        }
    }

    /// The headers of these messages in the selected mailbox. Messages that are gone are left out. The few whose
    /// first bytes hold no words are fetched again with more of their text, so their snippets reach the words.
    func headers(of uids: [UInt32]) async throws -> [IMAPMessageHeader] {
        guard !uids.isEmpty else { return [] }
        return try await exclusively { connection in
            try connection.requireSelected()
            let headers = try await connection.fetchHeaders(of: uids, textBytes: IMAPCommand.snippetBytes)
            let wordless = headers.filter { $0.snippet == .pastFetchedBytes }.map(\.uid)
            guard !wordless.isEmpty else { return headers }
            let longer = try await connection.fetchHeaders(of: wordless, textBytes: IMAPCommand.longSnippetBytes)
            let longerByUID = Dictionary(longer.map { ($0.uid, $0) }) { first, _ in first }
            return headers.map { longerByUID[$0.uid] ?? $0 }
        }
    }

    private func fetchHeaders(of uids: [UInt32], textBytes: Int) async throws -> [IMAPMessageHeader] {
        let reply = try await run(.uidFetch(uids: uids, items: IMAPCommand.headerItems(textBytes: textBytes)))
        return reply.data.compactMap { response in
            IMAPFetch(response: response).flatMap { IMAPMessageHeader(fetch: $0, fetchedTextBytes: textBytes) }
        }
    }

    /// These messages of the selected mailbox, whole. Messages that are gone are left out.
    func messages(_ uids: [UInt32]) async throws -> [IMAPMessageContent] {
        guard !uids.isEmpty else { return [] }
        return try await exclusively { connection in
            try connection.requireSelected()
            let reply = try await connection.run(.uidFetch(uids: uids, items: IMAPCommand.messageItems))
            return reply.data.compactMap { IMAPFetch(response: $0).flatMap(IMAPMessageContent.init(fetch:)) }
        }
    }

    /// Whether the server names the UIDs expunged from a mailbox, as it does once QRESYNC is enabled (RFC 7162
    /// §3.2.5). Without it an expunge shows only in the mailbox's message count.
    var namesExpungedUIDs: Bool { enabled.contains("QRESYNC") }

    /// What changed in the selected mailbox after `modSeq`: the UIDs whose flags changed, and when QRESYNC is
    /// enabled, the UIDs expunged. Without QRESYNC the server can't say which were.
    func changes(sinceModSeq modSeq: UInt64) async throws -> (flagged: [UInt32], expunged: IMAPExpunges) {
        try await exclusively { connection in
            try connection.requireSelected()
            let vanished = connection.namesExpungedUIDs
            let reply = try await connection.run(.uidFetchChanged(sinceModSeq: modSeq, vanished: vanished))
            let flagged = reply.data.compactMap { IMAPFetch(response: $0)?.items["UID"]?.number }
            guard vanished else { return (flagged, .unnamed) }
            let expunged = reply.data.flatMap { values -> [UInt32] in
                guard values.first?.atom?.uppercased() == "VANISHED", let set = values.last?.atom else { return [] }
                return IMAPCommand.uids(inSequenceSet: set)
            }
            return (flagged, .named(expunged))
        }
    }

    /// The read and starred flags of the selected mailbox's last `count` messages, by UID, for a server without
    /// CONDSTORE to compare with what they were.
    func flagMarks(ofLast count: Int) async throws -> [UInt32: FlagMarks] {
        try await exclusively { connection in
            guard case .selected(let selection) = connection.state else { throw IMAPError.wrongState }
            guard selection.messageCount > 0 else { return [:] }
            let reply = try await connection.run(.fetchFlags(from: max(1, selection.messageCount - count + 1)))
            var marks: [UInt32: FlagMarks] = [:]
            for fetch in reply.data.compactMap(IMAPFetch.init(response:)) {
                guard let uid = fetch.items["UID"]?.number else { continue }
                marks[uid] = FlagMarks(Set(fetch.items["FLAGS"]?.list?.compactMap(\.atom) ?? []))
            }
            return marks
        }
    }

    /// Adds `flags` to these messages of the selected mailbox, or removes them.
    func store(_ flags: Set<String>, add: Bool, on uids: [UInt32]) async throws {
        guard !uids.isEmpty, !flags.isEmpty else { return }
        try await exclusively { connection in
            try connection.requireSelected()
            _ = try await connection.run(.uidStore(uids: uids, flags: flags, add: add))
        }
    }

    /// Copies these messages of the selected mailbox to `mailbox`, or moves them there. Returns each message's UID
    /// in `mailbox`, by its UID here, as the server's COPYUID names them (RFC 4315); `nil` when it doesn't say.
    ///
    /// A move is a MOVE (RFC 6851), tried even when the server doesn't advertise it, as iCloud doesn't. A server
    /// that doesn't know the command answers BAD and has done nothing, so the messages are copied, then expunged.
    func transfer(_ uids: [UInt32], to mailbox: String, move: Bool) async throws -> IMAPCopy? {
        guard !uids.isEmpty else { return nil }
        return try await exclusively { connection in
            try connection.requireSelected()
            guard move else { return try await connection.copy(uids, to: mailbox) }
            do {
                let reply = try await connection.run(.uidMove(uids: uids, mailbox: mailbox))
                return (reply.statuses + [reply.completion]).lazy.compactMap(IMAPCopy.init(status:)).first
            } catch IMAPError.invalid(let status) {
                guard try await !connection.has("MOVE") else { throw IMAPError.invalid(status) }
                let copy = try await connection.copy(uids, to: mailbox)
                try await connection.markDeletedAndExpunge(uids)
                return copy
            }
        }
    }

    /// Removes these messages of the selected mailbox for good.
    func expunge(_ uids: [UInt32]) async throws {
        guard !uids.isEmpty else { return }
        try await exclusively { connection in
            try connection.requireSelected()
            try await connection.markDeletedAndExpunge(uids)
        }
    }

    private func copy(_ uids: [UInt32], to mailbox: String) async throws -> IMAPCopy? {
        let reply = try await run(.uidCopy(uids: uids, mailbox: mailbox))
        return (reply.statuses + [reply.completion]).lazy.compactMap(IMAPCopy.init(status:)).first
    }

    /// Flags these messages `\Deleted` and expunges them. Without UIDPLUS (RFC 4315) EXPUNGE can't name them, so it
    /// also removes whatever else in the mailbox was flagged `\Deleted`, as every IMAP client's EXPUNGE does. That
    /// EXPUNGE goes only to a server known to lack UIDPLUS, known before anything is flagged.
    private func markDeletedAndExpunge(_ uids: [UInt32]) async throws {
        let namesUIDs = try await has("UIDPLUS")
        _ = try await run(.uidStore(uids: uids, flags: [#"\Deleted"#], add: true))
        _ = try await run(namesUIDs ? .uidExpunge(uids: uids) : .expunge)
    }

    /// Adds `message` to `mailbox` with `flags`. Returns its UID there when the server says (APPENDUID, RFC 4315).
    func append(_ message: Data, to mailbox: String, flags: Set<String>) async throws -> MessageUID? {
        try await exclusively { connection in
            try connection.requireAuthenticated()
            let reply = try await connection.run(.append(mailbox: mailbox, flags: flags, message: message))
            guard let code = reply.completion.code("APPENDUID"), code.count == 2, let uidValidity = code[0].number,
                let uid = code[1].number
            else { return nil }
            return MessageUID(uidValidity: uidValidity, uid: uid)
        }
    }

    /// Waits in the selected mailbox for the server to report a change (RFC 2177), for up to `renewal`, then ends
    /// the IDLE. Cancelling closes the connection, since only the server's answer to DONE ends a read in progress,
    /// and throws `CancellationError`.
    func idle(renewingAfter renewal: Duration) async throws -> IdleEnd {
        do {
            return try await queue.run { try await self.idling(renewingAfter: renewal) }.cancellableValue
        } catch _ where Task.isCancelled {
            throw CancellationError()
        }
    }

    private func idling(renewingAfter renewal: Duration) async throws -> IdleEnd {
        guard case .selected(let selection) = state else { throw IMAPError.wrongState }
        let tag = newTag()
        try await send(Data("\(tag) IDLE\r\n".utf8))
        var changed = false
        return try await withThrowingTaskGroup(of: Void.self) { group in
            while true {
                // A server can stay quiet for the whole wait, so the read waits as long, and a minute more for the
                // answer to DONE. One that still hasn't answered has gone away.
                switch try await nextResponse(timeout: renewal + .seconds(60)) {
                case .continuation:
                    state = .idling(selection)
                    if changed {
                        try await endIdle()
                    } else {
                        group.addTask { await self.endIdle(after: renewal) }
                    }
                case .data(let values):
                    guard Self.isChange(values) else { continue }
                    changed = true
                    try await endIdle()
                case .status(let status):
                    // `* OK Still here` keeps the connection alive; a BYE is followed by the stream's end.
                    remember(capabilitiesIn: status)
                case .completion(tag, let status):
                    state = .selected(selection)
                    group.cancelAll()
                    switch status.condition {
                    case .ok: return changed ? .changed : .renewal
                    case .no: throw IMAPError.refused(status)
                    case .bad, .bye, .preauth: throw IMAPError.invalid(status)
                    }
                case .completion:
                    continue
                }
            }
        }
    }

    /// Ends the IDLE once `renewal` passes. Cancelled while the IDLE lasts, it closes the connection, which ends the
    /// read waiting on the server; cancelled once the IDLE is over, it does nothing.
    private func endIdle(after renewal: Duration) async {
        do {
            try await Task.sleep(for: renewal)
            try await endIdle()
        } catch {
            switch state {
            case .idling, .endingIdle: await close()
            case .notAuthenticated, .authenticated, .selected, .closed: break
            }
        }
    }

    /// Sends DONE, once, while the connection is idling.
    private func endIdle() async throws {
        guard case .idling(let selection) = state else { return }
        state = .endingIdle(selection)
        try await send(Data("DONE\r\n".utf8))
    }

    /// Whether an untagged response reports a change in the selected mailbox: `* 4 EXISTS`, `* 2 EXPUNGE`,
    /// `* 3 FETCH (FLAGS (\Seen))` or, with QRESYNC, `* VANISHED 41`. `RECENT` comes with `EXISTS`.
    static func isChange(_ values: [IMAPValue]) -> Bool {
        if values.first?.atom?.uppercased() == "VANISHED" { return true }
        guard values.count > 1, values[0].number != nil, let name = values[1].atom?.uppercased() else { return false }
        return ["EXISTS", "EXPUNGE", "FETCH"].contains(name)
    }

    /// Logs out and closes the connection, also when the server doesn't answer.
    func logout() async throws {
        try await exclusively { connection in
            guard connection.state != .closed else { return }
            do {
                _ = try await connection.run(.logout)
            } catch {
                await connection.close()
                throw error
            }
            await connection.close()
        }
    }

    // MARK: - Running commands

    /// Runs `operation` after every command called before it has finished.
    private func exclusively<T: Sendable>(
        _ operation: @escaping @Sendable (isolated IMAPConnection) async throws -> T
    ) async throws -> T {
        try await queue.run { try await operation(self) }.value
    }

    /// Sends `command` and reads up to its completion. Returns the untagged data that came with it. A command with
    /// literals sends each one when the server asks for it.
    private func run(_ command: IMAPCommand) async throws -> IMAPReply {
        guard state != .closed else { throw IMAPError.closed }
        let tag = newTag()
        var parts = try command.parts(tag: tag)[...]
        try await send(parts.removeFirst())
        var reply = IMAPReply()
        while true {
            switch try await nextResponse() {
            case .data(let values):
                reply.data.append(values)
            case .completion(tag, let status):
                switch status.condition {
                case .ok:
                    reply.completion = status
                    return reply
                case .no: throw IMAPError.refused(status)
                case .bad, .bye, .preauth: throw IMAPError.invalid(status)
                }
            case .status(let status):
                remember(capabilitiesIn: status)
                reply.statuses.append(status)
            case .continuation:
                guard let next = parts.popFirst() else {
                    throw IMAPError.invalid(IMAPStatus(condition: .bad, text: "Unexpected +"))
                }
                try await send(next)
            case .completion:
                // No other command is in flight.
                continue
            }
        }
    }

    private func newTag() -> String {
        defer { nextTag += 1 }
        return "A\(nextTag)"
    }

    private func nextResponse(timeout: Duration = .seconds(60)) async throws -> IMAPResponse {
        while true {
            if let response = framer.next() { return try IMAPParser.response(from: response) }
            let bytes = try await receive(timeout: timeout)
            guard !bytes.isEmpty else {
                await close()
                throw IMAPError.closed
            }
            framer.append(bytes)
        }
    }

    /// Writes to the socket. A socket that fails has lost the connection, as one the server dropped while it was idle
    /// does, so the connection closes and its owner opens a new one. The socket's error, such as `Network.NWError`
    /// 57, goes on up to say why.
    private func send(_ data: Data) async throws {
        do {
            try await transport.send(data)
        } catch {
            await close()
            throw error
        }
    }

    /// Reads from the socket, closing the connection when the socket fails, as `send(_:)` does.
    private func receive(timeout: Duration) async throws -> Data {
        do {
            return try await transport.receive(timeout: timeout)
        } catch {
            await close()
            throw error
        }
    }

    private func remember(capabilitiesIn status: IMAPStatus) {
        guard let names = status.code("CAPABILITY") else { return }
        capabilities = .known(Set(names.compactMap { $0.atom?.uppercased() }))
    }

    private func requireAuthenticated() throws {
        switch state {
        case .authenticated, .selected: return
        case .notAuthenticated, .idling, .endingIdle, .closed: throw IMAPError.wrongState
        }
    }

    private func requireSelected() throws {
        guard case .selected = state else { throw IMAPError.wrongState }
    }
}

/// What a mailbox's changes say of the messages expunged from it.
enum IMAPExpunges: Equatable, Sendable {
    /// These UIDs, all of them, as QRESYNC's VANISHED names them (RFC 7162 §3.2.10).
    case named([UInt32])
    /// Nothing named them: the server can't, without QRESYNC, or wasn't asked, as when the folder's HIGHESTMODSEQ
    /// didn't move. Only a message count short of what it should be then shows that some were.
    case unnamed
}

/// What came back for one command: its untagged responses, then its completion.
struct IMAPReply: Sendable {
    var data: [[IMAPValue]] = []
    var statuses: [IMAPStatus] = []
    var completion = IMAPStatus(condition: .ok)
}

#if canImport(notify)
    import Dispatch
    import notify
    import os

    /// Tells the other processes sharing the database that it changed (ADR-002). GRDB observes only the writes made
    /// through its own pool, so a process that hears another's signal re-checks its observations.
    ///
    /// Darwin notifications carry no payload, so the sender's identity rides in the notification's shared state.
    /// Two signals in quick succession can overwrite it; the worst case is one redundant or one skipped re-check, and
    /// the skipped one is caught by the next signal or the next read.
    ///
    /// The notification's name is the file's (`Name`), so a write is heard by the databases on its own file and by
    /// no other. The app and its extensions share one file and gain nothing from that; the tests, which each open
    /// a file of their own in one process, do, as the Linux signal below says. What it must not cost is the app and
    /// an extension arriving at two names for the shared file, which `ChangeSignalNameTests` and
    /// `ChangeSignalTests` hold. The name is logged as each database opens, so the two can be compared on a device.
    final class ChangeSignal: Sendable {
        private let id = UInt64.random(in: 1...UInt64.max)
        private let name: Name
        private let token: Int32

        /// `onForeignChange` runs on a private queue whenever a different `ChangeSignal` on the file at `path`, in
        /// any process, posts.
        init(path: String, onForeignChange: @escaping @Sendable () -> Void) {
            let name = Name(databaseAt: path)
            var token: Int32 = 0
            let queue = DispatchQueue(label: Name.base)
            let ownID = id
            // Unsafe because both calls write through a pointer. Safe: each points at a local that outlives the call.
            unsafe notify_register_dispatch(name.rawValue, &token, queue) { token in
                var sender: UInt64 = 0
                unsafe notify_get_state(token, &sender)
                if sender != ownID { onForeignChange() }
            }
            self.name = name
            self.token = token
            Logger(subsystem: "com.idanbirman.goodmail", category: "storage")
                .info("Changes to the database are signalled as \(name.rawValue, privacy: .public)")
        }

        deinit {
            notify_cancel(token)
        }

        func post() {
            notify_set_state(token, id)
            // Unsafe because the name passes as a C string. Safe: it lives through the call, which copies it.
            unsafe notify_post(name.rawValue)
        }
    }
#else
    import Synchronization

    /// Linux test builds have no Darwin notifications, so the signal reaches the other `ChangeSignal`s in this process
    /// only. That is all the tests need: they stand in for the app and its extension with two databases in one process.
    ///
    /// It reaches only the ones on the same file, which is the ones with the same `Name`, as on Darwin. The tests run
    /// side by side in one process, each on a file of its own, and a signal that crossed files had every write in one
    /// test re-run the streams every other test held open.
    final class ChangeSignal: Sendable {
        private typealias Listeners = [ObjectIdentifier: @Sendable () -> Void]

        private static let listeners = Mutex<[Name: Listeners]>([:])

        private let name: Name

        /// `onForeignChange` runs, before `post()` returns, whenever a different `ChangeSignal` on the file at `path`
        /// posts.
        init(path: String, onForeignChange: @escaping @Sendable () -> Void) {
            let name = Name(databaseAt: path)
            self.name = name
            Self.listeners.withLock { $0[name, default: [:]][ObjectIdentifier(self)] = onForeignChange }
        }

        deinit {
            Self.listeners.withLock { listeners in
                listeners[name]?[ObjectIdentifier(self)] = nil
                if listeners[name]?.isEmpty == true { listeners[name] = nil }
            }
        }

        func post() {
            let others = Self.listeners.withLock { listeners in
                (listeners[name] ?? [:]).filter { $0.key != ObjectIdentifier(self) }.map(\.value)
            }
            for onForeignChange in others { onForeignChange() }
        }
    }
#endif

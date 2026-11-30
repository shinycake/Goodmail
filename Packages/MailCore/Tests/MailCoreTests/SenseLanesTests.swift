import MailCore
import Synchronization
import Testing

/// Background requests to Apple's models go one at a time and wait for interactive ones; interactive ones never wait.
@Suite(.timeLimit(.minutes(1)))
struct SenseLanesTests {
    /// Work that runs until the test lets it end.
    private final class Gate: Sendable {
        private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>], entered: [String])>(
            (false, [], []))

        var entered: [String] { state.withLock { $0.entered } }

        func pass(_ name: String) async {
            await withCheckedContinuation { continuation in
                let open = state.withLock { state in
                    state.entered.append(name)
                    if !state.open { state.waiting.append(continuation) }
                    return state.open
                }
                if open { continuation.resume() }
            }
        }

        func open() {
            let waiting = state.withLock { state in
                state.open = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }

        func waitForEntries(_ count: Int) async {
            while entered.count < count { await Task.yield() }
        }
    }

    @Test func interactiveRequestsRunTogether() async {
        let lanes = SenseLanes()
        let gate = Gate()
        async let first = lanes.run(.interactive) { await gate.pass("a") }
        async let second = lanes.run(.interactive) { await gate.pass("b") }
        await gate.waitForEntries(2)
        gate.open()
        _ = await (first, second)
        #expect(Set(gate.entered) == ["a", "b"])
    }

    @Test func backgroundRequestsGoOneAtATime() async {
        let lanes = SenseLanes()
        let gate = Gate()
        let first = Task { await lanes.run(.background) { await gate.pass("first") } }
        await gate.waitForEntries(1)
        let second = Task { await lanes.run(.background) { await gate.pass("second") } }
        while lanes.waitingCount < 1 { await Task.yield() }
        #expect(gate.entered == ["first"])
        gate.open()
        _ = await (first.value, second.value)
        #expect(gate.entered == ["first", "second"])
    }

    @Test func backgroundRequestsWaitForInteractiveOnes() async {
        let lanes = SenseLanes()
        let gate = Gate()
        let menu = Task { await lanes.run(.interactive) { await gate.pass("menu") } }
        await gate.waitForEntries(1)
        let preview = Task { await lanes.run(.background) { await gate.pass("preview") } }
        while lanes.waitingCount < 1 { await Task.yield() }
        #expect(gate.entered == ["menu"])
        gate.open()
        _ = await (menu.value, preview.value)
        #expect(gate.entered == ["menu", "preview"])
    }

    @Test func aCancelledBackgroundRequestLeavesTheLine() async {
        let lanes = SenseLanes()
        let gate = Gate()
        let menu = Task { await lanes.run(.interactive) { await gate.pass("menu") } }
        await gate.waitForEntries(1)
        let preview = Task { await lanes.run(.background) { await gate.pass("preview") } }
        while lanes.waitingCount < 1 { await Task.yield() }
        preview.cancel()
        #expect(await preview.value == nil)
        #expect(lanes.waitingCount == 0)
        gate.open()
        _ = await menu.value
        #expect(gate.entered == ["menu"])
    }
}

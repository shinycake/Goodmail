import Testing

@testable import MailNotifications

/// iOS takes one alert for a push, from whichever of the fetch and its deadline comes first.
struct PushHandoverTests {
    /// A handover of words, to a handler known by its number.
    private func waiting() -> PushHandover<String, Int> {
        PushHandover(push: "push", handler: 7)
    }

    @Test func beforeAnythingIsClaimedTheDeadlineShowsThePushAsItCame() {
        var handover = waiting()
        let handed = handover.expire()
        #expect(handed?.alert == "push")
        #expect(handed?.handler == 7)
    }

    @Test func onceTheMailIsClaimedTheDeadlineShowsItsNewestThread() {
        var handover = waiting()
        handover.claim(plain: "plain")
        let handed = handover.expire()
        #expect(handed?.alert == "plain")
        #expect(handed?.handler == 7)
    }

    @Test func theFetchHandsOverWhatItMakesOfWhatTheDeadlineWouldShow() {
        var silenced = waiting()
        let quiet = silenced.deliver { "quiet \($0)" }
        #expect(quiet?.alert == "quiet push")

        var fetched = waiting()
        fetched.claim(plain: "plain")
        let pictured = fetched.deliver { "\($0) with a picture" }
        #expect(pictured?.alert == "plain with a picture")
    }

    @Test(arguments: [false, true])
    func anAlertIsHandedOverOnce(claimed: Bool) {
        var handover = waiting()
        if claimed { handover.claim(plain: "plain") }
        let first = handover.expire()
        #expect(first != nil)

        let deadline = handover.expire()
        #expect(deadline == nil, "the deadline after the alert")
        let fetch = handover.deliver { _ in "late" }
        #expect(fetch == nil, "the fetch after the deadline")
        handover.claim(plain: "plain")
        let afterClaim = handover.expire()
        #expect(afterClaim == nil, "a claim after the alert changes nothing")
    }

    @Test func aSecondClaimKeepsTheFirst() {
        var handover = waiting()
        handover.claim(plain: "first")
        handover.claim(plain: "second")
        let handed = handover.expire()
        #expect(handed?.alert == "first")
    }
}

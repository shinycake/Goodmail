import Foundation
import MailCore
import Testing

/// A request goes to Apple's on-device model when it can take it, and to Private Cloud Compute only when allowed and
/// the device can't.
struct SenseRouteTests {
    private let ready = SenseRoute.Model.ready(speaks: true, fits: true)

    @Test func theDeviceGoesFirst() {
        #expect(SenseRoute.choose(policy: .cloudAllowed, onDevice: ready, privateCloud: ready) == .use(.onDevice))
    }

    @Test(arguments: [
        SenseRoute.Model.ready(speaks: false, fits: true), .ready(speaks: true, fits: false), .unavailable(.notReady),
        .unavailable(.deviceNotEligible),
    ])
    func theCloudTakesWhatTheDeviceCant(onDevice: SenseRoute.Model) {
        #expect(
            SenseRoute.choose(policy: .cloudAllowed, onDevice: onDevice, privateCloud: ready) == .use(.privateCloud))
        #expect(
            SenseRoute.choose(policy: .onDeviceOnly, onDevice: onDevice, privateCloud: ready) != .use(.privateCloud))
    }

    @Test func aLanguageNeitherReadsSaysSo() {
        let foreign = SenseRoute.Model.ready(speaks: false, fits: true)
        #expect(
            SenseRoute.choose(policy: .cloudAllowed, onDevice: foreign, privateCloud: foreign)
                == .none(.unsupportedLanguage))
        #expect(
            SenseRoute.choose(policy: .onDeviceOnly, onDevice: foreign, privateCloud: ready)
                == .none(.unsupportedLanguage))
    }

    @Test func aTextTooLongForTheDeviceWithoutTheCloudSaysSo() {
        let long = SenseRoute.Model.ready(speaks: true, fits: false)
        #expect(SenseRoute.choose(policy: .cloudAllowed, onDevice: long, privateCloud: .notAllowed) == .none(.tooLong))
    }

    @Test func aUsedUpQuotaSaysWhenItResets() {
        let tomorrow = Date(timeIntervalSince1970: 1_800_000_000)
        let long = SenseRoute.Model.ready(speaks: true, fits: false)
        #expect(
            SenseRoute.choose(policy: .cloudAllowed, onDevice: long, privateCloud: .quotaReached(resetsAt: tomorrow))
                == .none(.quotaReached(resetsAt: tomorrow)))
        // Work kept on the device doesn't mention the cloud's quota.
        #expect(
            SenseRoute.choose(policy: .onDeviceOnly, onDevice: long, privateCloud: .quotaReached(resetsAt: tomorrow))
                == .none(.tooLong))
    }

    @Test func noModelSaysWhyTheDeviceCant() {
        #expect(
            SenseRoute.choose(
                policy: .cloudAllowed, onDevice: .unavailable(.appleIntelligenceOff), privateCloud: .notAllowed)
                == .none(.unavailable(.appleIntelligenceOff)))
    }
}

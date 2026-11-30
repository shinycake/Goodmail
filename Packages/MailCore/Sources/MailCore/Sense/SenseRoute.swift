public import Foundation

/// Which model a request goes to: Apple's on-device model when it can take it, Private Cloud Compute when the
/// request may leave the device and the on-device model can't, and none otherwise. Apple's guidance is to start on
/// the device and go to the cloud only for what the device can't do.
public enum SenseRoute: Equatable, Sendable {
    case use(SenseModel)
    case none(SenseFailure)

    /// Whether a request may leave the device.
    public enum Policy: Equatable, Sendable {
        /// Work the person didn't ask for one by one, such as a preview for every email, which would spend their
        /// daily Private Cloud Compute requests.
        case onDeviceOnly
        /// Work the person asks for, which may go to Private Cloud Compute when the device can't do it.
        case cloudAllowed
    }

    /// Whether a model can take a request now.
    public enum Model: Equatable, Sendable {
        /// It runs, and says whether it reads the request's language and whether the request fits its context.
        case ready(speaks: Bool, fits: Bool)
        case unavailable(SenseUnavailable)
        /// Private Cloud Compute only: the person's daily requests are used up.
        case quotaReached(resetsAt: Date?)
        /// Private Cloud Compute only: the app may not use it, or the person turned it off.
        case notAllowed
    }

    public static func choose(policy: Policy, onDevice: Model, privateCloud: Model) -> SenseRoute {
        if case .ready(true, true) = onDevice { return .use(.onDevice) }
        let cloud = policy == .cloudAllowed ? privateCloud : .notAllowed
        if case .ready(true, true) = cloud { return .use(.privateCloud) }
        return .none(failure(onDevice: onDevice, privateCloud: cloud))
    }

    /// The reason that says most about what stopped the request: what the cloud would have done when the device
    /// couldn't, else what stopped the device.
    private static func failure(onDevice: Model, privateCloud: Model) -> SenseFailure {
        if case .quotaReached(let resetsAt) = privateCloud { return .quotaReached(resetsAt: resetsAt) }
        let models = [onDevice, privateCloud]
        if models.contains(where: { if case .ready(false, _) = $0 { true } else { false } }) {
            return .unsupportedLanguage
        }
        if models.contains(where: { if case .ready(true, false) = $0 { true } else { false } }) { return .tooLong }
        if case .unavailable(let reason) = onDevice { return .unavailable(reason) }
        if case .unavailable(let reason) = privateCloud { return .unavailable(reason) }
        return .failed
    }
}

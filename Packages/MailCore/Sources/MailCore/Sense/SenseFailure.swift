public import Foundation

/// Which of Apple's models answers a request.
public enum SenseModel: Equatable, Sendable {
    /// Apple's on-device model: the request never leaves the device.
    case onDevice
    /// Apple's model on Private Cloud Compute, which keeps nothing it reads.
    case privateCloud
}

/// Why a model can't run on this device now.
public enum SenseUnavailable: Equatable, Sendable {
    /// The device can't run Apple Intelligence.
    case deviceNotEligible
    /// Apple Intelligence is turned off.
    case appleIntelligenceOff
    /// The model is still downloading or the system isn't ready for it.
    case notReady
}

/// Why a request to Apple's models gave no answer. A feature treats each as "no suggestion" and never shows it as an
/// error, as Apple's guidance asks of features people didn't ask for one by one.
public enum SenseFailure: Error, Equatable, Sendable {
    /// The person turned the feature or Apple Intelligence in Goodmail off.
    case off
    case unavailable(SenseUnavailable)
    /// Neither model it may use reads the text's language.
    case unsupportedLanguage
    /// The text is too long for every model it may use.
    case tooLong
    /// The model's safety guardrails or the model itself declined.
    case declined
    /// The person used their Private Cloud Compute requests for the day.
    case quotaReached(resetsAt: Date?)
    /// The system is limiting requests, as it does in the background.
    case rateLimited
    /// The model took longer than the request allows.
    case timedOut
    /// Private Cloud Compute couldn't be reached.
    case network
    case cancelled
    /// Anything else, logged where it happened.
    case failed
}

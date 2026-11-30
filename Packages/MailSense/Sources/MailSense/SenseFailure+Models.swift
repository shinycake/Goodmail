import FoundationModels
import MailCore

extension SenseFailure {
    /// The failure an error from Apple's framework, a timeout or a cancellation stands for.
    init(_ error: any Error) {
        switch error {
        case let failure as SenseFailure: self = failure
        case is CancellationError: self = .cancelled
        case let error as LanguageModelError:
            switch error {
            case .contextSizeExceeded: self = .tooLong
            case .rateLimited: self = .rateLimited
            case .guardrailViolation, .refusal: self = .declined
            case .unsupportedLanguageOrLocale: self = .unsupportedLanguage
            case .timeout: self = .timedOut
            default: self = .failed
            }
        case let error as PrivateCloudComputeLanguageModel.Error:
            switch error {
            case .networkFailure: self = .network
            case .quotaLimitReached(let limit): self = .quotaReached(resetsAt: limit.resetDate)
            case .serviceUnavailable: self = .unavailable(.notReady)
            @unknown default: self = .failed
            }
        case let error as SystemLanguageModel.Error:
            switch error {
            case .assetsUnavailable: self = .unavailable(.notReady)
            @unknown default: self = .failed
            }
        default: self = .failed
        }
    }
}

extension SenseUnavailable {
    init(_ reason: SystemLanguageModel.Availability.UnavailableReason) {
        switch reason {
        case .deviceNotEligible: self = .deviceNotEligible
        case .appleIntelligenceNotEnabled: self = .appleIntelligenceOff
        case .modelNotReady: self = .notReady
        @unknown default: self = .notReady
        }
    }

    init(_ reason: PrivateCloudComputeLanguageModel.Availability.UnavailableReason) {
        switch reason {
        case .deviceNotEligible: self = .deviceNotEligible
        case .systemNotReady: self = .notReady
        @unknown default: self = .notReady
        }
    }
}

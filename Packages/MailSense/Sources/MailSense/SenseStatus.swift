public import Foundation
import FoundationModels
public import MailCore

/// What Apple's models can do for Goodmail on this device now, for Settings to say.
public enum SenseStatus: Equatable, Sendable {
    /// The person turned Apple Intelligence in Goodmail off.
    case off
    /// What each model can do. `privateCloud` is `nil` when this build or the person doesn't use it.
    case on(onDevice: OnDevice, privateCloud: PrivateCloud?)

    public enum OnDevice: Equatable, Sendable {
        case ready
        case unavailable(SenseUnavailable)
    }

    public enum PrivateCloud: Equatable, Sendable {
        case ready(nearingLimit: Bool)
        case limitReached(resetsAt: Date?)
        case unavailable(SenseUnavailable)
    }

    /// What the models can do here now under `permissions`, for Settings to say.
    public static func current(_ permissions: SenseEngine.Permissions = .chosen) -> SenseStatus {
        guard permissions.isOn() else { return .off }
        let onDevice = onDevice(SystemLanguageModel.default.availability)
        guard SenseChoices.isPrivateCloudEntitled, permissions.allowsPrivateCloud() else {
            return .on(onDevice: onDevice, privateCloud: nil)
        }
        return .on(onDevice: onDevice, privateCloud: privateCloud(PrivateCloudComputeLanguageModel()))
    }

    static func onDevice(_ availability: SystemLanguageModel.Availability) -> OnDevice {
        switch availability {
        case .available: .ready
        case .unavailable(let reason): .unavailable(SenseUnavailable(reason))
        }
    }

    static func privateCloud(_ model: PrivateCloudComputeLanguageModel) -> PrivateCloud {
        switch model.availability {
        case .available:
            switch model.quotaUsage.status {
            case .belowLimit(let below): .ready(nearingLimit: below.isApproachingLimit)
            case .limitReached: .limitReached(resetsAt: model.quotaUsage.resetDate)
            @unknown default: .ready(nearingLimit: false)
            }
        case .unavailable(let reason): .unavailable(SenseUnavailable(reason))
        }
    }
}

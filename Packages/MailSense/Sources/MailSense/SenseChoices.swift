import Foundation

/// The person's choices for Apple Intelligence in Goodmail. They stay on this device, rather than follow the person
/// to their others, since each device runs its own models and has its own eligibility.
public enum SenseChoices {
    /// Whether Goodmail uses Apple's models at all. On by default: the on-device model keeps mail on the device.
    public static var isOn: Bool {
        get { defaults.object(forKey: isOnKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: isOnKey) }
    }

    /// Whether a request the device can't answer may go to Private Cloud Compute. On by default, and offered only
    /// when the app may use it.
    public static var allowsPrivateCloud: Bool {
        get { defaults.object(forKey: allowsPrivateCloudKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: allowsPrivateCloudKey) }
    }

    /// Whether this build may use Private Cloud Compute: Apple grants the entitlement on request, and calling the
    /// model without it ends the app, so the app's Info.plist says so only in builds signed with it.
    public static var isPrivateCloudEntitled: Bool {
        Bundle.main.object(forInfoDictionaryKey: entitlementKey) as? Bool ?? false
    }

    public static let isOnKey = "appleIntelligence.on"
    public static let allowsPrivateCloudKey = "appleIntelligence.privateCloud"
    static let entitlementKey = "GoodmailPrivateCloudCompute"
    private static var defaults: UserDefaults { .standard }
}

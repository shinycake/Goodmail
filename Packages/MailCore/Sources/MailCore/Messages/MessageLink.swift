public import Foundation

/// Where a link tapped in a message goes. A `mailto:` link is a new message in Goodmail, from the account reading
/// it, rather than one in another mail app. A link to a file on this device, or one in a scheme Goodmail itself
/// answers, goes nowhere: a message must not open local files, or drive the app that shows it, as a transfer code in
/// a message would by starting to receive a stranger's accounts. Anything else opens outside.
public enum MessageLink: Equatable, Sendable {
    case compose(Draft)
    case outside(URL)
    case refused

    /// `appSchemes` are the URL schemes the app answers itself (`AppSchemes`), lowercased.
    public init(_ url: URL, account: AccountID, appSchemes: Set<String>) {
        if let draft = Draft(mailto: url, from: account) {
            self = .compose(draft)
        } else if let scheme = url.scheme?.lowercased(), scheme != "file", !appSchemes.contains(scheme) {
            self = .outside(url)
        } else {
            self = .refused
        }
    }
}

/// The URL schemes an app tells the system it answers.
public enum AppSchemes {
    /// This app's schemes, lowercased.
    public static let registered = schemes(in: Bundle.main.infoDictionary)

    /// The schemes an Info.plist lists under `CFBundleURLTypes`, lowercased.
    static func schemes(in info: [String: Any]?) -> Set<String> {
        let types = info?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        return Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
    }
}

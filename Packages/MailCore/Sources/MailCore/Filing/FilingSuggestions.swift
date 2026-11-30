import Foundation

/// The labels Move suggests for mail, from where the reader filed earlier mail from the same people: first the same
/// address, then anyone at the same company's domain. A label is suggested only once the reader's own filing shows a
/// habit, so a label used once for a domain suggests nothing.
public enum FilingSuggestions {
    /// At most this many, so the suggestions stay a glance above the full list.
    public static let limit = 2
    /// How many of the newest filed conversations from those people are read: habits change.
    public static let history = 200

    /// One earlier conversation from someone the mail is from, filed under a label.
    public struct Filed: Hashable, Sendable {
        public let senderAddress: String
        public let labelID: String

        public init(senderAddress: String, labelID: String) {
            self.senderAddress = senderAddress
            self.labelID = labelID
        }
    }

    /// The labels to suggest, best first: three points for each conversation from the same address, one for each from
    /// the same domain, and at least three in all. Only `offered` labels are suggested, in their order when tied, and
    /// none of `excluded`, such as the labels the mail already has.
    public static func suggest(
        from filed: [Filed], senders: Set<String>, offered: [String], excluded: Set<String>
    ) -> [String] {
        let addresses = Set(senders.map { $0.lowercased() })
        let domains = Set(addresses.compactMap(sharedDomain))
        var scores: [String: Int] = [:]
        for conversation in filed {
            let address = conversation.senderAddress.lowercased()
            let points =
                if addresses.contains(address) {
                    3
                } else if let domain = sharedDomain(of: address), domains.contains(domain) {
                    1
                } else {
                    0
                }
            scores[conversation.labelID, default: 0] += points
        }
        let order = Dictionary(offered.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return
            scores
            .filter { label, score in score >= 3 && order[label] != nil && !excluded.contains(label) }
            .sorted { ($1.value, order[$0.key] ?? 0) < ($0.value, order[$1.key] ?? 0) }
            .prefix(limit)
            .map(\.key)
    }

    /// The domain of an address that only one organization's people have, such as a company's; `nil` for a domain
    /// anyone can sign up at, whose senders share nothing.
    public static func sharedDomain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let domain = address[address.index(after: at)...].lowercased()
        guard !domain.isEmpty, !ImageTrustRule.publicMailDomains.contains(domain) else { return nil }
        return domain
    }
}

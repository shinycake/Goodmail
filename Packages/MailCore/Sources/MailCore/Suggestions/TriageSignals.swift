import Foundation

/// What a message's sender and subject tell of it when no unsubscribe link does: a service's automated notice, a
/// receipt, a delivered parcel. They let the suggestions reach mail Apple's model can't read, as Hebrew mail, or mail
/// read with Apple Intelligence off (ADR-058).
extension Triage.Facts {
    /// Whether `address` is a machine's: its name before the `@` says no one reads replies, or names a service's
    /// round, as `no-reply@`, `notifications@` or `alerts@`; or it sends from a domain kept for bulk mail, as
    /// `hello@email.uber.com`. A person's address never matches, so their mail stays out of every suggestion.
    static func looksAutomated(_ address: String) -> Bool {
        let lowered = address.lowercased()
        guard let at = lowered.lastIndex(of: "@") else { return false }
        let local = lowered[..<at]
        let squeezed = local.filter { $0.isLetter || $0.isNumber }
        if squeezed.contains("noreply") || squeezed.contains("donotreply") { return true }
        let words = Set(local.split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: automatedNames) { return true }
        let labels = lowered[lowered.index(after: at)...].split(separator: ".")
        return labels.count >= 3 && bulkSubdomains.contains(String(labels[0]))
    }

    private static let automatedNames: Set<String> = [
        "notification", "notifications", "notify", "alert", "alerts", "update", "updates", "news", "newsletter",
        "newsletters", "digest", "mailer", "bounce", "bounces", "automated", "system", "account", "accounts",
        "security", "billing", "receipt", "receipts", "order", "orders", "shipping", "shipment", "invoice",
        "invoices", "info", "marketing", "promo", "promotions", "offers", "deals",
    ]

    private static let bulkSubdomains: Set<String> = [
        "email", "em", "e", "mail", "mailer", "news", "newsletter", "notifications", "notify", "updates", "info",
        "marketing", "mkt", "send", "bounce", "reply",
    ]
}

extension Triage.SubjectSays {
    /// What `subject` says the message is, or `nil` when it names neither a receipt nor a parcel that came. Only
    /// phrases that can't mean anything else count: "order" alone is also "in order to".
    init?(subject: String) {
        let lowered = subject.lowercased()
        if Self.deliveredPhrases.contains(where: lowered.contains),
            !Self.notDeliveredPhrases.contains(where: lowered.contains)
        {
            self = .delivered
        } else if Self.receiptPhrases.contains(where: lowered.contains) {
            self = .receipt
        } else {
            return nil
        }
    }

    private static let deliveredPhrases = [
        "delivered", "has arrived", "was dropped off", "נמסר", "נמסרה", "המשלוח הגיע", "החבילה הגיעה",
    ]
    private static let notDeliveredPhrases = [
        "undelivered", "not delivered", "n't be delivered", "n’t be delivered", "could not be delivered",
        "delivery failed", "failed delivery", "to be delivered", "will be delivered", "לא נמסר",
    ]
    private static let receiptPhrases = [
        "receipt", "invoice", "your order", "order confirm", "order #", "order no", "payment received",
        "payment confirm", "thanks for your purchase", "thank you for your purchase", "your purchase",
        "קבלה", "חשבונית", "אישור הזמנה", "אישור תשלום", "תודה על ההזמנה", "תודה על הרכישה",
    ]
}

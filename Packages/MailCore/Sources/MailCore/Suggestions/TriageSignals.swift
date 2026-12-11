import Foundation

/// What a message's sender and subject tell of it when no unsubscribe link does: a service's automated notice, a
/// receipt, a delivered parcel. They let the suggestions reach mail Apple's model can't read, as Hebrew mail, or mail
/// read with Apple Intelligence off (ADR-058).
extension Triage.Facts {
    /// Whether `address` is a machine's: its name before the `@` says no one reads replies, or names a service's
    /// round, as `no-reply@`, `notifications@` or `alerts@`; or it sends from a domain kept for bulk mail, as
    /// `hello@em.uber.com`. A person's address never matches, so their mail stays out of every suggestion.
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

    /// Words that name a machine's round, never a person's inbox: `info@` or `billing@` may be someone's desk.
    private static let automatedNames: Set<String> = [
        "notification", "notifications", "notify", "alert", "alerts", "update", "updates", "news", "newsletter",
        "newsletters", "digest", "mailer", "bounce", "bounces", "automated", "receipt", "receipts", "order",
        "orders", "tracking", "shipping", "shipment", "shipments", "invoice", "invoices", "marketing", "promo",
        "promotions", "offers", "deals",
    ]

    /// Subdomains kept for bulk mail. Not `mail.` or `email.`, which universities give people, as `mail.huji.ac.il`.
    private static let bulkSubdomains: Set<String> = [
        "em", "news", "newsletter", "notifications", "notify", "updates", "marketing", "mkt", "send", "bounce",
    ]
}

extension Triage.SubjectSays {
    /// What `subject` says the message is, or `nil` when it names neither a receipt nor a parcel that came. Only
    /// phrases that can't mean anything else count: "order" alone is also "in order to", and "has arrived" alone may
    /// be a bill's, so a delivery also names the parcel.
    init?(subject: String) {
        let lowered = subject.lowercased()
        let says = { (phrases: [String]) in phrases.contains(where: lowered.contains) }
        if says(Self.deliveredPhrases), says(Self.parcelWords), !says(Self.notDeliveredPhrases) {
            self = .delivered
        } else if says(Self.receiptPhrases) {
            self = .receipt
        } else {
            return nil
        }
    }

    private static let deliveredPhrases = [
        "delivered", "has arrived", "was dropped off", "נמסר", "נמסרה", "הגיע", "הגיעה",
    ]
    private static let parcelWords = [
        "package", "parcel", "order", "shipment", "delivery", "חבילה", "משלוח", "הזמנה",
    ]
    private static let notDeliveredPhrases = [
        "undelivered", "not delivered", "n't be delivered", "n’t be delivered", "could not be delivered",
        "delivery failed", "failed delivery", "to be delivered", "will be delivered", "being delivered",
        "on its way", "out for delivery", "לא נמסר", "לא הגיע", "בדרך",
    ]
    /// Hebrew "קבלה" only in phrases: alone it's also inside "התקבלה", "was received". "אישור הזמנה" is left out, as
    /// it's as often a booking still to come.
    private static let receiptPhrases = [
        "receipt", "invoice", "your order", "order confirm", "order #", "order no.", "order number",
        "payment received", "payment confirm", "thanks for your purchase", "thank you for your purchase",
        "your purchase", "קבלה על", "קבלה מס", "קבלה מספר", "קבלה עבור", "קבלה דיגיטלית", "חשבונית", "אישור תשלום",
        "תודה על ההזמנה", "תודה על הרכישה",
    ]
}

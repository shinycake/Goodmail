import Foundation

/// The pictures a message's HTML shows in place: the parts its `cid:` addresses name. A part is inline because the
/// body shows it, not because its headers say so: senders give every file a `Content-ID`, and one the body doesn't
/// show would otherwise be nowhere, neither in the body nor among the files.
enum InlineImages {
    /// The Content-IDs `html` shows as pictures, lower-cased: in an image's `src`, a `background`, or a style's
    /// `url()`. A link to a part, or an `object` Apple Mail writes for a PDF, shows nothing.
    static func contentIDs(shownIn html: String) -> Set<String> {
        guard html.contains("cid:") else { return [] }
        let shown = /(?i)(?:\b(?:src|background)\s*=\s*["']?|url\(\s*["']?)cid:([^"'\s>)]+)/
        return Set(
            html.matches(of: shown).map { match in
                let id = String(match.output.1)
                return (id.removingPercentEncoding ?? id).lowercased()
            })
    }

    /// Whether `html` shows `attachment` in place.
    static func shows(_ attachment: Attachment, in shown: Set<String>) -> Bool {
        guard attachment.mimeType.hasPrefix("image/"), let id = attachment.contentID else { return false }
        return shown.contains(id.lowercased())
    }

    /// `attachments` with the ones `body` doesn't show listed as files. Messages stored before a part's place in the
    /// body decided this call every part with a `Content-ID` inline.
    static func listingUnshown(_ attachments: [Attachment], of body: MessageBody) -> [Attachment] {
        guard attachments.contains(where: \.isInline) else { return attachments }
        let shown = body.html.map(contentIDs(shownIn:)) ?? []
        return attachments.map { attachment in
            var attachment = attachment
            attachment.isInline = attachment.isInline && shows(attachment, in: shown)
            return attachment
        }
    }
}

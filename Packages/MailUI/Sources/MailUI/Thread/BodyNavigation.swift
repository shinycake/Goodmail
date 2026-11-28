import Foundation
import WebKit

/// What a message's web view does with a navigation it is asked about. The view loads one page, the body's own, and a
/// link the reader taps leaves the web view. Anything else that would take the page's place is the mail's doing, as a
/// `<meta http-equiv="refresh">` that puts a live remote page in the card as if it were the message, and is refused.
nonisolated enum BodyNavigation: Equatable {
    /// The body's own page.
    case load
    /// A link the reader tapped, which opens outside the web view.
    case open(URL)
    /// Nothing the view started and nothing the reader asked for.
    case refuse

    /// The address a body's own navigation asks about: `loadHTMLString(_:baseURL:)` loads it on no base, which WebKit
    /// reports as a blank page's.
    static let bodyAddress = "about:blank"

    /// The navigation delegate is asked before WebKit names the navigation, so the body's own load is told by what it
    /// must be: not the reader's doing (`type` is `.other`), in the main frame, to `bodyAddress`, and only while the
    /// view `awaitsBody`, from starting on a page until that page commits. Once it has, nothing else loads there, so
    /// a page can't even blank itself.
    init(to url: URL?, type: WKNavigationType, inMainFrame: Bool, awaitsBody: Bool) {
        switch type {
        case .linkActivated:
            self = url.map(Self.open) ?? .refuse
        case .other where inMainFrame && awaitsBody && url?.absoluteString == Self.bodyAddress:
            self = .load
        default:
            self = .refuse
        }
    }

    /// The decision for `action`. A navigation that names no frame asks for a new window, which a message never gets.
    @MainActor
    init(_ action: WKNavigationAction, awaitsBody: Bool) {
        self.init(
            to: action.request.url, type: action.navigationType,
            inMainFrame: action.targetFrame?.isMainFrame == true, awaitsBody: awaitsBody)
    }
}

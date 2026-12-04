import UIKit
import WebKit

/// Keeps text selected in a Mac Catalyst `WKWebView` readable in dark and light mode.
///
/// On Mac Catalyst, `WKScrollView` places UIKit's selection overlay above `WKContentView` and fills its rectangles
/// with the opaque macOS selection color (`selectedTextBackgroundColor`), hiding the glyphs underneath. Blending that
/// overlay with `lightenBlendMode` in dark mode and `multiplyBlendMode` in light mode preserves the native highlight
/// while letting the glyphs show through.
final class WebSelectionBlend {
    private weak var webView: WKWebView?
    private var sublayers: NSKeyValueObservation?

    init(webView: WKWebView) {
        self.webView = webView
        #if targetEnvironment(macCatalyst)
            sublayers = webView.scrollView.layer.observe(\.sublayers, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.apply() }
            }
        #endif
    }

    isolated deinit {
        sublayers?.invalidate()
    }

    func apply() {
        #if targetEnvironment(macCatalyst)
            guard let webView else { return }
            let filter = Self.blendFilter(for: webView.traitCollection.userInterfaceStyle)
            for host in Self.selectionHosts(in: webView.scrollView) {
                host.layer.compositingFilter = filter
            }
        #endif
    }

    nonisolated static func blendFilter(for style: UIUserInterfaceStyle) -> String {
        style == .dark ? "lightenBlendMode" : "multiplyBlendMode"
    }

    /// UIKit's selection container is a plain `UIView` sibling placed after the `UITextInput` content view inside
    /// `WKScrollView`.
    static func selectionHosts(in scrollView: UIScrollView) -> [UIView] {
        guard let contentIndex = scrollView.subviews.firstIndex(where: { $0 is any UITextInput }) else { return [] }
        return scrollView.subviews.dropFirst(contentIndex + 1).filter { type(of: $0) == UIView.self }
    }
}

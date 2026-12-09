import MailCore
import UIKit

/// The chips under the subject, and what each does: a code goes to the clipboard, a page opens outside the app, the
/// calendar sheet shows over the reader, an event added from it opens in Calendar, and Maps finds the place.
extension ThreadViewController {
    func actionChipViews() -> [UIView] {
        let chips = viewModel.actionChips
        guard !chips.isEmpty else { return [] }
        actionChipsRow.configure(chips, tint: viewModel.accountColor.uiColor)
        // In line with the subject's text in letters; the chat has no header, and starts at the bubbles' edge.
        let inset: CGFloat = viewModel.layout == .classic ? 4 : 0
        actionChipsRow.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 0, leading: inset, bottom: 0, trailing: inset)
        actionChipsRow.onTap = { [weak self] chip in self?.perform(chip) }
        return [actionChipsRow]
    }

    /// Chips are read after the conversation shows. When the reader is already down in it, the row arriving above
    /// would push what they read down; the offset grows by the row instead, so it stays where it was.
    func keepPlace(below row: UIView) {
        let atTop = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1
        guard !atTop else { return }
        view.layoutIfNeeded()
        scrollView.contentOffset.y += row.frame.height + stack.spacing
    }

    private func perform(_ chip: ActionChip) {
        switch chip {
        case .copyCode(let code):
            UIPasteboard.general.string = code
            viewModel.actions?.say(
                String(
                    localized: "Copied \u{2068}\(code)\u{2069}", table: "ActionChips", bundle: .module,
                    comment:
                        "Notice after the chip copied a sign-in code; the argument is the code. Keep the invisible marks around it."
                ))
        case .track(let parcel):
            openURL(parcel.trackingURL)
        case .checkIn(let booking):
            if let page = booking.checkIn { openURL(page) }
        case .calendar(let entry):
            calendarEditing = CalendarEditing.present(entry, from: self) { [weak self] outcome in
                self?.calendarEditing = nil
                if outcome == .added { self?.viewModel.addedToCalendar(entry) }
            }
        case .inCalendar(let entry):
            if let calendar = Self.calendarURL(showing: entry.start) { openURL(calendar) }
        case .directions(let place):
            var maps = URLComponents(string: "https://maps.apple.com/")
            maps?.queryItems = [URLQueryItem(name: "q", value: place.query)]
            if let url = maps?.url { openURL(url) }
        }
    }

    /// Calendar, on `day` where it can be: iOS's link to a day counts seconds since 2001.
    static func calendarURL(showing day: Date) -> URL? {
        #if targetEnvironment(macCatalyst)
            // The Mac's Calendar has no link to a day: nothing handles calshow: there, and ical: opens Calendar.
            URL(string: "ical://")
        #else
            URL(string: "calshow:\(Int(day.timeIntervalSinceReferenceDate))")
        #endif
    }
}

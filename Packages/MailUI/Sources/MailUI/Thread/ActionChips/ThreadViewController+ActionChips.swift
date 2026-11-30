import MailCore
import UIKit

/// The chips under the subject, and what each does: a page opens outside the app, the calendar sheet shows over the
/// reader, and Maps finds the place.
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

    private func perform(_ chip: ActionChip) {
        switch chip {
        case .track(let parcel):
            openURL(parcel.trackingURL)
        case .checkIn(let booking):
            if let page = booking.checkIn { openURL(page) }
        case .calendar(let entry):
            calendarEditing = CalendarEditing.present(entry, from: self) { [weak self] in
                self?.calendarEditing = nil
            }
        case .directions(let place):
            var maps = URLComponents(string: "https://maps.apple.com/")
            maps?.queryItems = [URLQueryItem(name: "q", value: place.query)]
            if let url = maps?.url { openURL(url) }
        }
    }
}

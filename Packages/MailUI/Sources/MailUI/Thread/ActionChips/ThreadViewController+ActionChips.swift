import MailCore
import UIKit

/// The chips under the subject, and what each does: a page opens outside the app, the calendar sheet shows over the
/// reader, and Maps finds the place.
extension ThreadViewController {
    func actionChipViews() -> [UIView] {
        let chips = viewModel.actionChips
        guard !chips.isEmpty else { return [] }
        actionChipsRow.configure(chips, tint: viewModel.accountColor.uiColor)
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

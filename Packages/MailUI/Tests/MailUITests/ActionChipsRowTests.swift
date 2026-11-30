import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// The chips under a subject sit side by side only when each fits whole on one line, and stack otherwise.
@MainActor
struct ActionChipsRowTests {
    private let festival = CalendarEntry(
        source: .booking(.event), title: "Mozart's 2026 Festival of Lights General Admission",
        start: .now.addingTimeInterval(2 * 24 * 3600), end: nil, isAllDay: false, timeZone: nil, location: nil)

    private func laidOut(_ chips: [ActionChip], width: CGFloat) -> [UIView] {
        let row = ActionChipsRow(frame: CGRect(x: 0, y: 0, width: width, height: 0))
        row.configure(chips, tint: .systemRed)
        // As the reader does: lay it out, give it the height it then asks for, and lay it out again, so a chip
        // squeezed by an earlier pass must not then measure as fitting.
        for _ in 0..<3 {
            row.setNeedsLayout()
            row.layoutIfNeeded()
            row.frame.size.height =
                row.systemLayoutSizeFitting(
                    CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                ).height
        }
        row.layoutIfNeeded()
        let stack = row.subviews.compactMap { $0 as? UIStackView }.first
        return stack?.arrangedSubviews ?? []
    }

    @Test func chipsThatDontFitSideBySideStackEachOnOneLine() throws {
        let chips = laidOut(
            [.calendar(festival), .directions(Place(name: "Mozart's Coffee Roasters", address: nil))], width: 320)
        try #require(chips.count == 2)
        #expect(chips[1].frame.minY >= chips[0].frame.maxY)
        // On one line each, so both are as tall as a chip of a single word, and none is narrower than its title.
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        for chip in chips { #expect(chip.frame.width >= min(chip.sizeThatFits(unbounded).width, 320) - 0.5) }
        let single = laidOut([.directions(Place(name: "Café", address: nil))], width: 320)
        #expect(chips.map(\.frame.height) == [single[0].frame.height, single[0].frame.height])
    }

    @Test func chipsThatFitStaySideBySide() throws {
        let chips = laidOut(
            [
                .directions(Place(name: "Café", address: nil)),
                .checkIn(
                    .init(
                        kind: .flight("LY 8"), name: "LY 8", start: nil)),
            ], width: 320)
        try #require(chips.count == 2)
        #expect(chips[0].frame.minY == chips[1].frame.minY)
    }

    @Test func aLongNameIsCutWithoutASpaceBeforeTheEllipsis() {
        #expect(ActionChip.calendar(festival).title.hasPrefix("\u{2068}Mozart's 2026 Festival…\u{2069}"))
    }
}

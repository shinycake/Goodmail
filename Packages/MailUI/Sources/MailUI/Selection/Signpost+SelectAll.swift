import MailCore

extension Signpost {
    /// From Select All being asked for, on touch or with ⌘A, to every row being picked: the store lists every thread,
    /// the view model picks them, and the list takes the rows and shows the pick on those on screen, with Select
    /// mode's bars on touch. A wait that Done or a newer one ended shows as an interval that picked nothing.
    static let selectAll = Signpost("SelectAll")
}

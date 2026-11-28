import SwiftUI
import WidgetKit

#if canImport(MailIntents)
    import MailCore
    import MailIntents
    import MailStore
#endif

@main
struct WidgetsBundle: WidgetBundle {
    init() {
        #if canImport(MailIntents)
            // The database opens off the main actor; each intent waits for it, and fails with why it couldn't open.
            registerMailIntentsHost {
                let database = try await WidgetDatabase.shared.value()
                return WidgetHost(database: database)
            }
        #endif
    }

    var body: some Widget {
        InboxWidget()
        #if canImport(MailIntents)
            NewMessageControl()
        #endif
    }
}

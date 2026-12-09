import MailCore
import Testing

/// Which snippets read as a style sheet, as a plain part that is its HTML with only the tags taken out gives.
struct SnippetStyleSheetTests {
    @Test(arguments: [
        "Pending Verification Email 96 @media only screen{a:hover{color:#08c;text-decoration:underline!important}}",
        "body { font-family: Helvetica; }",
        ".footer-wrapper .sosumi p{text-align:left!important}",
        "table.body [class=section]{background-color:transparent}",
        // Reads like a rule, so it counts: rare in a message's first words, and the snippet is all it costs.
        "Agenda{Note: bring a laptop}",
    ])
    func styleSheets(_ text: String) {
        #expect(SnippetText.isStyleSheet(text))
    }

    @Test(arguments: [
        "Lunch at noon?",
        "Use {name} in the template",
        "Meeting at 10:30 {room 4}",
        "פגישה מחר {חדר: 4}",
        "if (x) { return y; }",
    ])
    func words(_ text: String) {
        #expect(!SnippetText.isStyleSheet(text))
    }
}

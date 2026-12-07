import Foundation
import Testing

/// Message web views allow plain `http://` email images once the reader permits remote content, while app networking
/// (`URLSession`) keeps strict App Transport Security (ADR-003).
struct WebContentATSTests {
    private struct InfoPlist: Decodable {
        struct AppTransportSecurity: Decodable {
            let allowsArbitraryLoadsInWebContent: Bool?
            let allowsArbitraryLoads: Bool?

            private enum CodingKeys: String, CodingKey {
                case allowsArbitraryLoadsInWebContent = "NSAllowsArbitraryLoadsInWebContent"
                case allowsArbitraryLoads = "NSAllowsArbitraryLoads"
            }
        }

        let appTransportSecurity: AppTransportSecurity?

        private enum CodingKeys: String, CodingKey {
            case appTransportSecurity = "NSAppTransportSecurity"
        }
    }

    private static let infoPlistURL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../../../Config/Goodmail-Info.plist")
        .standardized

    @Test func appAllowsArbitraryLoadsInWebContentWithoutDisablingATSGlobally() throws {
        let data = try Data(contentsOf: Self.infoPlistURL)
        let plist = try PropertyListDecoder().decode(InfoPlist.self, from: data)
        let ats = try #require(plist.appTransportSecurity, "NSAppTransportSecurity is declared")
        #expect(
            ats.allowsArbitraryLoadsInWebContent == true,
            "WKWebView must allow plain http:// email images once remote content is permitted")
        #expect(
            ats.allowsArbitraryLoads != true,
            "App URLSession traffic must keep strict App Transport Security")
    }
}

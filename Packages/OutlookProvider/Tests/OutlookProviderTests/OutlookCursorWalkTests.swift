import Foundation
import MailCore
import Testing

@testable import OutlookProvider

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// Graph gives a folder's delta link only at the end of a round that lists everything in the folder, so a new
/// cursor walks all of Deleted Items. The walk wants one URL from it: it asks for the largest pages and keeps no
/// message.
struct OutlookCursorWalkTests {
    private static let trashDelta = "me/mailFolders/AATrash/messages/delta"

    private static func mailbox(_ request: URLRequest) -> String? {
        switch (request.graphPath, request.query("$orderby")) {
        case ("me/messages", "lastModifiedDateTime desc"): return "latest-modified"
        case ("me/messages", "lastModifiedDateTime"): return "modified-since"
        case (trashDelta, _):
            switch (request.query("$skiptoken"), request.query("$deltatoken")) {
            case (nil, nil): return "trash-delta-start"
            case ("s1", nil): return "trash-delta-s1"
            case (nil, "d1"): return "trash-delta-d1"
            default: return "status-410"
            }
        default: return FixtureGraph.mailbox(request)
        }
    }

    @Test func everyPageOfTheWalkAsksForTheLargestPageGraphGives() async throws {
        let graph = FixtureGraph(Self.mailbox)
        let outlook = try await OutlookClient.signedIn(to: graph)

        let cursor = try OutlookCursor(try await outlook.currentCursor())

        let walk = graph.requests.filter { $0.graphPath == Self.trashDelta }
        #expect(walk.map { $0.query("$skiptoken") } == [nil, "s1"], "the first page, then the one its link names")
        #expect(
            walk.map { $0.value(forHTTPHeaderField: "Prefer") }
                == Array(repeating: #"IdType="ImmutableId", odata.maxpagesize=1000"#, count: 2))
        #expect(cursor.deletedItems?.absoluteString.hasSuffix("$deltatoken=d1") == true)
    }

    /// The round that reads message IDs is sent as it always was: its IDs have to match the index's, and what the
    /// preference for immutable IDs does in company isn't something to find out there.
    @Test func aRoundOfChangesAsksOnlyForImmutableIDs() async throws {
        let graph = FixtureGraph(Self.mailbox)
        let outlook = try await OutlookClient.signedIn(to: graph)
        let cursor = OutlookCursor(
            modifiedSince: Date(timeIntervalSince1970: 1_794_303_000), readAtModifiedSince: ["m3"],
            deletedItems: URL(string: "https://graph.microsoft.com/v1.0/\(Self.trashDelta)?$deltatoken=d1"))

        _ = try await outlook.changes(since: cursor.rawValue)

        let round = try #require(graph.requests.first { $0.graphPath == Self.trashDelta })
        #expect(round.value(forHTTPHeaderField: "Prefer") == #"IdType="ImmutableId""#)
    }

    /// The walk reads each page's link and nothing of its messages, whatever they hold.
    @Test(arguments: [
        (
            #"{"value": [{"subject": "no id"}, 7], "@odata.nextLink": "https://graph.microsoft.com/v1.0/next"}"#,
            GraphDeltaLink.next(URL(string: "https://graph.microsoft.com/v1.0/next")!)
        ),
        (
            #"{"value": [], "@odata.deltaLink": "https://graph.microsoft.com/v1.0/delta"}"#,
            GraphDeltaLink.delta(URL(string: "https://graph.microsoft.com/v1.0/delta")!)
        ),
    ])
    func aPagesLinkReadsWithoutItsMessages(json: String, link: GraphDeltaLink) throws {
        #expect(try JSONDecoder.graph.decode(GraphDeltaLink.self, from: Data(json.utf8)) == link)
    }
}

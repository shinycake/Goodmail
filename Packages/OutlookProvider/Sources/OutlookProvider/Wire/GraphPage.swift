import Foundation

/// One page of a Graph collection, with the link to the next when there is one.
struct GraphPage<Item: Decodable>: Decodable {
    let value: [Item]
    let nextLink: URL?

    private enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
    }
}

/// A mail folder, as `mailFolders` lists it.
struct GraphFolder: Decodable {
    let id: String
    let displayName: String
    let childFolderCount: Int?
}

/// How a page of a delta query ends. Graph ends every page with exactly one link: the next page of the round, or
/// the delta link that starts the next round.
enum GraphDeltaLink: Decodable, Equatable {
    case next(URL)
    case delta(URL)

    private enum CodingKeys: String, CodingKey {
        case nextLink = "@odata.nextLink"
        case deltaLink = "@odata.deltaLink"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let next = try container.decodeIfPresent(URL.self, forKey: .nextLink) {
            self = .next(next)
        } else {
            self = .delta(try container.decode(URL.self, forKey: .deltaLink))
        }
    }
}

/// One page of a delta query: what it reports, and its link.
struct GraphDeltaPage<Item: Decodable>: Decodable {
    let value: [Item]
    let link: GraphDeltaLink

    private enum CodingKeys: String, CodingKey {
        case value
    }

    init(from decoder: any Decoder) throws {
        value = try decoder.container(keyedBy: CodingKeys.self).decode([Item].self, forKey: .value)
        link = try GraphDeltaLink(from: decoder)
    }
}

/// A message as a delta query reports it: changed, or removed from the folder.
struct DeltaMessage: Decodable {
    struct Removed: Decodable {
        let reason: String?
    }

    let id: String
    let conversationId: String?
    let removed: Removed?

    private enum CodingKeys: String, CodingKey {
        case id, conversationId
        case removed = "@removed"
    }
}

/// A message as the modified-since query lists it.
struct ModifiedMessage: Decodable {
    static let fields = "id,conversationId,lastModifiedDateTime"

    let id: String
    let conversationId: String?
    let lastModifiedDateTime: Date
}

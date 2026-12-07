import Foundation

/// The screen a smart link opens, and the campaign it carries.
public struct AdinizeLink: Equatable, Sendable {
    /// The link's address on the link domain, such as `summer-shoes`.
    public let slug: String
    /// The screen to open, as a path such as `/product/42`.
    public let path: String
    /// The link's campaign fields, such as `utm_source` and `utm_campaign`.
    public let campaign: [String: String]

    public init(slug: String, path: String, campaign: [String: String]) {
        self.slug = slug
        self.path = path
        self.campaign = campaign
    }

    init?(json data: Data) {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let slug = object["link"] as? String,
            let path = object["path"] as? String,
            path.hasPrefix("/")
        else { return nil }

        let campaign = (object["campaign"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        self.init(slug: slug, path: path, campaign: campaign)
    }
}

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Opens your app on the screen a smart link names, both when the app is
/// already installed and on its first launch after install.
///
/// ```swift
/// let adinize = Adinize(linkDomain: "go.example.com")
///
/// // In scene(_:continue:), for a link tapped with the app installed:
/// if let link = try await adinize.link(for: url) { router.open(link.path) }
///
/// // Once, at first launch:
/// if let link = try await adinize.firstLaunchLink() { router.open(link.path) }
/// ```
///
/// On iOS the first launch finds its link only through the clipboard: the
/// link's page copies the link when the person taps "Get the app". Reading
/// the clipboard shows iOS's paste prompt, so call `firstLaunchLink()` at the
/// moment the app explains why. Adinize never matches a phone by its network
/// or model, which Apple's rules forbid.
public final class Adinize: @unchecked Sendable {
    public let linkDomain: String

    let session: URLSession
    let defaults: UserDefaults
    let pasteboard: () -> URL?

    static let installIdKey = "adinize.install_id"
    static let firstLaunchKey = "adinize.first_launch_checked"

    public convenience init(linkDomain: String) {
        self.init(linkDomain: linkDomain, session: .shared, defaults: .standard, pasteboard: Adinize.systemPasteboardURL)
    }

    init(linkDomain: String, session: URLSession, defaults: UserDefaults, pasteboard: @escaping () -> URL?) {
        self.linkDomain = linkDomain.lowercased()
        self.session = session
        self.defaults = defaults
        self.pasteboard = pasteboard
    }

    static let userAgent = "adinize-ios/0.1.0"
    private let lock = NSLock()
    private var firstLaunchRunning = false

    /// A random id for this install, kept until the app is deleted. Send it
    /// as `anon_id` and `visitor_id` with the events your backend sends to
    /// Adinize, so they keep the campaign of the link that brought the
    /// install.
    public var installId: String {
        lock.lock()
        defer { lock.unlock() }
        if let id = defaults.string(forKey: Adinize.installIdKey) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Adinize.installIdKey)
        return id
    }

    /// The link a tapped URL names, or nil when the URL is not on the link
    /// domain or names no link.
    public func link(for url: URL) async throws -> AdinizeLink? {
        guard let slug = slug(of: url) else { return nil }
        var request = URLRequest(url: endpoint("links/\(slug)"))
        request.httpMethod = "GET"
        return try await send(request)
    }

    /// The link that brought this install. It runs until it gets a final
    /// answer, then answers nil without a network call: a failed call
    /// (offline, a busy server) throws and tries again at the next launch.
    ///
    /// Pass `trackingAllowed: true` only when the person allowed tracking in
    /// App Tracking Transparency. Adinize then reports the install to the ad
    /// platforms with its campaign; without it, the install is reported with
    /// no campaign.
    public func firstLaunchLink(trackingAllowed: Bool = false) async throws -> AdinizeLink? {
        guard beginFirstLaunch() else { return nil }
        var finished = false
        defer { endFirstLaunch(finished: finished) }

        guard let url = pasteboard(), let token = clickToken(in: url) else {
            finished = true
            return nil
        }

        let body: [String: Any] = [
            "install_id": installId,
            "platform": "ios",
            "click": token,
            "app_data": [
                "os": "ios",
                "os_version": Adinize.osVersion(),
                "advertiser_tracking_enabled": trackingAllowed
            ]
        ]

        var request = URLRequest(url: endpoint("installs"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let link = try await send(request)
            finished = true
            return link
        } catch AdinizeError.http(status: 400) {
            finished = true
            return nil
        }
    }

    private func beginFirstLaunch() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if firstLaunchRunning || defaults.bool(forKey: Adinize.firstLaunchKey) { return false }
        firstLaunchRunning = true
        return true
    }

    private func endFirstLaunch(finished: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if finished { defaults.set(true, forKey: Adinize.firstLaunchKey) }
        firstLaunchRunning = false
    }

    static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    func slug(of url: URL) -> String? {
        guard url.scheme == "https", url.host?.lowercased() == linkDomain else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 1, let slug = parts.first.map(String.init),
              slug.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil
        else { return nil }
        return slug
    }

    func clickToken(in url: URL) -> String? {
        guard slug(of: url) != nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let token = items.first(where: { $0.name == "adz_click" })?.value,
              token.range(of: "^[a-z0-9]{16,64}$", options: .regularExpression) != nil
        else { return nil }
        return token
    }

    private func endpoint(_ path: String) -> URL {
        URL(string: "https://\(linkDomain)/_adinize/v1/\(path)")!
    }

    private func send(_ request: URLRequest) async throws -> AdinizeLink? {
        var request = request
        request.setValue(Adinize.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        switch http.statusCode {
        case 200: return AdinizeLink(json: data)
        case 404: return nil
        default: throw AdinizeError.http(status: http.statusCode)
        }
    }

    static func systemPasteboardURL() -> URL? {
        #if canImport(UIKit) && !os(watchOS)
        guard UIPasteboard.general.hasURLs || UIPasteboard.general.hasStrings else { return nil }
        if let url = UIPasteboard.general.url { return url }
        return UIPasteboard.general.string.flatMap(URL.init(string:))
        #else
        return nil
        #endif
    }
}

public enum AdinizeError: Error, Equatable {
    /// Adinize answered with an unexpected HTTP status, such as 429 when
    /// the app called too often.
    case http(status: Int)
}

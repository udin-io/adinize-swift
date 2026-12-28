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

    static let userAgent = "adinize-ios/0.2.0"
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

    /// `installId` as the UUID the App Store takes at a purchase. Pass it with
    /// every purchase, and Apple itself then tells Adinize which install paid:
    ///
    /// ```swift
    /// let result = try await product.purchase(options: [.appAccountToken(adinize.purchaseToken)])
    /// ```
    public var purchaseToken: UUID {
        // `installId` is a UUID this class wrote.
        UUID(uuidString: installId)!
    }

    /// Tells Adinize that the person signed up, so the sign-up counts for the
    /// ad that brought the install. Call it once, when the account exists.
    ///
    /// Pass `trackingAllowed: true` only when the person allowed tracking in
    /// App Tracking Transparency. After one call with `false`, no
    /// later sign-up or purchase of this install goes to an ad platform.
    ///
    /// `firstLaunchLink()` ties the install to its ad, so it comes first: until
    /// it has its answer this throws `firstLaunchNotChecked`. That, or a failed
    /// call (offline, a busy server), needs a call again later. The same
    /// sign-up sent twice counts once.
    public func signedUp(trackingAllowed: Bool) async throws {
        try await report("sign_up", proof: nil, trackingAllowed: trackingAllowed)
    }

    /// Tells Adinize about a purchase, a subscription or the start of a free
    /// trial. `signedTransaction` is StoreKit's `jwsRepresentation` of the
    /// verified transaction. Adinize checks Apple's signature and reads the
    /// amount from it, so the app sends no price.
    ///
    /// ```swift
    /// if case .success(let verification) = result {
    ///     try await adinize.purchased(signedTransaction: verification.jwsRepresentation,
    ///                                 trackingAllowed: allowed)
    /// }
    /// ```
    ///
    /// `trackingAllowed` and an error work as in `signedUp`. The same
    /// transaction sent twice counts once, and a sandbox one never counts.
    public func purchased(signedTransaction: String, trackingAllowed: Bool) async throws {
        try await report("purchase", proof: signedTransaction, trackingAllowed: trackingAllowed)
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

        let request = try post("installs", ["click": token], trackingAllowed: trackingAllowed)
        do {
            let link = try await send(request)
            finished = true
            return link
        } catch AdinizeError.http(status: 400) {
            finished = true
            return nil
        }
    }

    private func report(_ event: String, proof: String?, trackingAllowed: Bool) async throws {
        guard firstLaunchChecked else { throw AdinizeError.firstLaunchNotChecked }
        var body = ["event": event]
        body["proof"] = proof
        let request = try post("events", body, trackingAllowed: trackingAllowed)
        let status = try await answer(to: request)?.status
        // 404 is a server from before these calls: there is nobody to tell.
        if let status, !(200...299).contains(status), status != 404 {
            throw AdinizeError.http(status: status)
        }
    }

    private func post(_ path: String, _ fields: [String: String], trackingAllowed: Bool) throws -> URLRequest {
        var body: [String: Any] = fields
        body["install_id"] = installId
        body["platform"] = "ios"
        body["app_data"] = [
            "os": "ios",
            "os_version": Adinize.osVersion(),
            "advertiser_tracking_enabled": trackingAllowed
        ] as [String: Any]

        var request = URLRequest(url: endpoint(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private var firstLaunchChecked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return defaults.bool(forKey: Adinize.firstLaunchKey)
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
        guard let (status, data) = try await answer(to: request) else { return nil }
        switch status {
        case 200: return AdinizeLink(json: data)
        case 404: return nil
        default: throw AdinizeError.http(status: status)
        }
    }

    private func answer(to request: URLRequest) async throws -> (status: Int, data: Data)? {
        var request = request
        request.setValue(Adinize.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse).map { ($0.statusCode, data) }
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
    /// `firstLaunchLink()` has not had its answer yet, so nobody knows the ad
    /// this install came from. Call it first, then send the event again.
    case firstLaunchNotChecked
}

import XCTest
@testable import Adinize

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            request.httpBody = data
        }
        StubProtocol.requests.append(request)
        let (status, body) = StubProtocol.handler?(request) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AdinizeTests: XCTestCase {
    let payload = #"{"link":"shoes","path":"/product/42","campaign":{"utm_source":"meta"}}"#.data(using: .utf8)!
    let token = "abcdefghijklmnopqrstuvwxyz234567"
    var clipboard: URL?

    func makeAdinize() -> Adinize {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "adinize-test-\(UUID().uuidString)")!
        return Adinize(linkDomain: "Go.Example.com", session: URLSession(configuration: config),
                       defaults: defaults, pasteboard: { [unowned self] in self.clipboard })
    }

    override func setUp() {
        StubProtocol.requests = []
        StubProtocol.handler = nil
        clipboard = nil
    }

    func testATappedLinkReadsItsScreenFromTheLinkDomain() async throws {
        StubProtocol.handler = { _ in (200, self.payload) }
        let link = try await makeAdinize().link(for: URL(string: "https://go.example.com/shoes")!)

        XCTAssertEqual(link, AdinizeLink(slug: "shoes", path: "/product/42", campaign: ["utm_source": "meta"]))
        XCTAssertEqual(StubProtocol.requests.first?.url?.absoluteString,
                       "https://go.example.com/_adinize/v1/links/shoes")
    }

    func testAURLOnAnotherHostOrPathAsksNothing() async throws {
        let adinize = makeAdinize()
        for url in ["https://evil.example/shoes", "http://go.example.com/shoes",
                    "https://go.example.com/a/b", "https://go.example.com/_adinize"] {
            let link = try await adinize.link(for: URL(string: url)!)
            XCTAssertNil(link, url)
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testAnUnknownLinkIsNilAndAnOutageThrows() async throws {
        let adinize = makeAdinize()
        StubProtocol.handler = { _ in (404, Data()) }
        let missing = try await adinize.link(for: URL(string: "https://go.example.com/nope")!)
        XCTAssertNil(missing)

        StubProtocol.handler = { _ in (429, Data()) }
        do {
            _ = try await adinize.link(for: URL(string: "https://go.example.com/nope")!)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? AdinizeError, .http(status: 429))
        }
    }

    func testFirstLaunchSendsTheCopiedClickOnceWithTheInstallId() async throws {
        let adinize = makeAdinize()
        clipboard = URL(string: "https://go.example.com/shoes?adz_click=\(token)")
        StubProtocol.handler = { _ in (200, self.payload) }

        let link = try await adinize.firstLaunchLink(trackingAllowed: true)
        XCTAssertEqual(link?.path, "/product/42")

        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://go.example.com/_adinize/v1/installs")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["click"] as? String, token)
        XCTAssertEqual(body["platform"] as? String, "ios")
        XCTAssertEqual(body["install_id"] as? String, adinize.installId)
        let appData = try XCTUnwrap(body["app_data"] as? [String: Any])
        XCTAssertEqual(appData["os"] as? String, "ios")
        XCTAssertEqual(appData["advertiser_tracking_enabled"] as? Bool, true)
        XCTAssertNotNil(appData["os_version"] as? String)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "adinize-ios/0.2.0")

        let again = try await adinize.firstLaunchLink()
        XCTAssertNil(again)
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    func testAFailedFirstLaunchTriesAgainAndANoMatchDoesNot() async throws {
        let adinize = makeAdinize()
        clipboard = URL(string: "https://go.example.com/shoes?adz_click=\(token)")

        StubProtocol.handler = { _ in (503, Data()) }
        do {
            _ = try await adinize.firstLaunchLink()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? AdinizeError, .http(status: 503))
        }

        StubProtocol.handler = { _ in (404, Data()) }
        let none = try await adinize.firstLaunchLink()
        XCTAssertNil(none)
        XCTAssertEqual(StubProtocol.requests.count, 2)

        let again = try await adinize.firstLaunchLink()
        XCTAssertNil(again)
        XCTAssertEqual(StubProtocol.requests.count, 2)
    }

    func testFirstLaunchSendsNoTrackingUnlessTheAppSaysSo() async throws {
        clipboard = URL(string: "https://go.example.com/shoes?adz_click=\(token)")
        StubProtocol.handler = { _ in (200, self.payload) }
        _ = try await makeAdinize().firstLaunchLink()

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: StubProtocol.requests[0].httpBody!) as? [String: Any])
        XCTAssertEqual((body["app_data"] as? [String: Any])?["advertiser_tracking_enabled"] as? Bool, false)
    }

    func testFirstLaunchIgnoresAClipboardThatHoldsNoLinkOfThisDomain() async throws {
        for copied in ["https://evil.example/shoes?adz_click=\(token)",
                       "https://go.example.com/shoes",
                       "https://go.example.com/shoes?adz_click=../../x"] {
            clipboard = URL(string: copied)
            let link = try await makeAdinize().firstLaunchLink()
            XCTAssertNil(link, copied)
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func body(of request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testASignUpNamesTheInstallAndWhetherTrackingIsAllowed() async throws {
        let adinize = try await launched()
        StubProtocol.handler = { _ in (202, Data("{}".utf8)) }
        try await adinize.signedUp(trackingAllowed: false)
        try await adinize.signedUp(trackingAllowed: true)

        let first = StubProtocol.requests[0]
        XCTAssertEqual(first.url?.absoluteString, "https://go.example.com/_adinize/v1/events")
        XCTAssertEqual(first.httpMethod, "POST")
        let sent = try body(of: first)
        XCTAssertEqual(sent["event"] as? String, "sign_up")
        XCTAssertEqual(sent["install_id"] as? String, adinize.installId)
        XCTAssertEqual(sent["platform"] as? String, "ios")
        XCTAssertNil(sent["proof"])
        XCTAssertEqual((sent["app_data"] as? [String: Any])?["advertiser_tracking_enabled"] as? Bool, false)

        let allowed = try body(of: StubProtocol.requests[1])
        XCTAssertEqual((allowed["app_data"] as? [String: Any])?["advertiser_tracking_enabled"] as? Bool, true)
    }

    func testAnEventBeforeTheFirstLaunchHasItsAnswerThrowsAndSendsNothing() async throws {
        let adinize = makeAdinize()
        clipboard = URL(string: "https://go.example.com/shoes?adz_click=\(token)")
        StubProtocol.handler = { _ in (503, Data()) }
        _ = try? await adinize.firstLaunchLink()

        do {
            try await adinize.signedUp(trackingAllowed: false)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? AdinizeError, .firstLaunchNotChecked)
        }
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    /// An app whose first launch has its answer, with no link copied.
    func launched() async throws -> Adinize {
        let adinize = makeAdinize()
        _ = try await adinize.firstLaunchLink()
        return adinize
    }

    func testAPurchaseSendsTheTransactionAppleSigned() async throws {
        let adinize = try await launched()
        StubProtocol.handler = { _ in (202, Data("{}".utf8)) }
        try await adinize.purchased(signedTransaction: "header.payload.signature", trackingAllowed: true)

        let sent = try body(of: StubProtocol.requests[0])
        XCTAssertEqual(sent["event"] as? String, "purchase")
        XCTAssertEqual(sent["proof"] as? String, "header.payload.signature")
    }

    func testAServerWithoutTheseCallsIsNoErrorAndABusyOneThrows() async throws {
        let adinize = try await launched()
        StubProtocol.handler = { _ in (404, Data()) }
        try await adinize.signedUp(trackingAllowed: false)

        StubProtocol.handler = { _ in (503, Data()) }
        do {
            try await adinize.purchased(signedTransaction: "header.payload.signature", trackingAllowed: false)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? AdinizeError, .http(status: 503))
        }
    }

    func testThePurchaseTokenIsTheInstallId() {
        let adinize = makeAdinize()
        XCTAssertEqual(adinize.purchaseToken.uuidString.lowercased(), adinize.installId)
    }

    func testTheInstallIdStaysTheSame() {
        let adinize = makeAdinize()
        XCTAssertEqual(adinize.installId, adinize.installId)
        XCTAssertNotNil(UUID(uuidString: adinize.installId))
    }
}

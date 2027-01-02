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
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "adinize-ios/0.1.0")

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

    func testThePackageShipsItsPrivacyFileForApple() throws {
        let url = try XCTUnwrap(privacyFile, "the built package holds no PrivacyInfo.xcprivacy")
        let file = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])

        let functions = try XCTUnwrap(file["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(functions.map { $0["NSPrivacyAccessedAPIType"] as? String },
                       ["NSPrivacyAccessedAPICategoryUserDefaults"])
        XCTAssertEqual(functions.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1"])

        let data = try XCTUnwrap(file["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let purposes = Dictionary(uniqueKeysWithValues: data.map { type in
            (type["NSPrivacyCollectedDataType"] as? String,
             (type["NSPrivacyCollectedDataTypePurposes"] as? [String] ?? [])
                .map { $0.replacingOccurrences(of: "NSPrivacyCollectedDataTypePurpose", with: "") })
        })
        let all = ["DeveloperAdvertising", "Analytics", "AppFunctionality"]
        XCTAssertEqual(purposes, ["NSPrivacyCollectedDataTypeDeviceID": all,
                                  "NSPrivacyCollectedDataTypeAdvertisingData": all,
                                  "NSPrivacyCollectedDataTypeProductInteraction": ["DeveloperAdvertising", "Analytics"],
                                  "NSPrivacyCollectedDataTypeOtherDataTypes": all])
        for type in data {
            XCTAssertEqual(type["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
            XCTAssertEqual(type["NSPrivacyCollectedDataTypeTracking"] as? Bool, true)
        }
    }

    /// The file inside the package's own resource bundle, which a build puts
    /// beside the tests or in the app that runs them.
    var privacyFile: URL? {
        let tests = Bundle(for: AdinizeTests.self)
        let places = [tests.resourceURL, tests.bundleURL.deletingLastPathComponent(), Bundle.main.resourceURL]
        return places.compactMap { $0?.appendingPathComponent("Adinize_Adinize.bundle") }
            .compactMap(Bundle.init(url:))
            .compactMap { $0.url(forResource: "PrivacyInfo", withExtension: "xcprivacy") }
            .first
    }

    func testTheInstallIdStaysTheSame() {
        let adinize = makeAdinize()
        XCTAssertEqual(adinize.installId, adinize.installId)
        XCTAssertNotNil(UUID(uuidString: adinize.installId))
    }
}

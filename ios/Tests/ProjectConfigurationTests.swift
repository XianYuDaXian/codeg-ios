import XCTest
@testable import Codeg

final class ProjectConfigurationTests: XCTestCase {
    func testVoiceWireFormatAndChunking() {
        XCTAssertEqual(AudioSelfCheck.failures(), [])
    }

    func testTrustedServerOriginIncludesPortAndScheme() throws {
        let base = "https://lan.example:8081"
        XCTAssertTrue(originsMatch(try XCTUnwrap(URL(string: base + "/workspace")), base))
        XCTAssertFalse(originsMatch(try XCTUnwrap(URL(string: "http://lan.example:8081")), base))
        XCTAssertFalse(originsMatch(try XCTUnwrap(URL(string: "https://lan.example:8082")), base))
    }

    func testHostAllowsLocalHTTPMicrophoneGenericFilesActivitiesAndCodegURL() {
        let info = Bundle.main.infoDictionary ?? [:]
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "app.codeg.mobile")
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Codeg")
        XCTAssertEqual(info["MinimumOSVersion"] as? String, "17.3")

        let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]]
        let schemes = urlTypes?.compactMap { $0["CFBundleURLSchemes"] as? [String] }.flatMap { $0 }
        XCTAssertEqual(schemes, ["codeg"])

        let ats = info["NSAppTransportSecurity"] as? [String: Any]
        XCTAssertEqual(ats?["NSAllowsLocalNetworking"] as? Bool, true)
        XCTAssertEqual(ats?["NSAllowsArbitraryLoads"] as? Bool, false)
        XCTAssertFalse((info["NSLocalNetworkUsageDescription"] as? String ?? "").isEmpty)
        XCTAssertFalse((info["NSMicrophoneUsageDescription"] as? String ?? "").isEmpty)
        XCTAssertEqual(info["NSSupportsLiveActivities"] as? Bool, true)
        XCTAssertEqual(info["UIBackgroundModes"] as? [String], ["audio"])
        XCTAssertEqual(info["LSSupportsOpeningDocumentsInPlace"] as? Bool, false)

        let documents = info["CFBundleDocumentTypes"] as? [[String: Any]]
        let types = documents?.compactMap { $0["LSItemContentTypes"] as? [String] }.flatMap { $0 } ?? []
        for uti in ["public.item", "public.data", "public.content", "public.image", "public.movie", "public.audio", "public.plain-text"] {
            XCTAssertTrue(types.contains(uti), uti)
        }
    }

    func testShareExtensionPredicateNamesEveryRequestedType() throws {
        let share = try plugin("CodegShare.appex")
        XCTAssertEqual(share.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Codeg")
        XCTAssertEqual(share.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String, "app.codeg.mobile.share")
        let ext = try XCTUnwrap(share.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])
        XCTAssertEqual(ext["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        XCTAssertEqual(ext["NSExtensionPrincipalClass"] as? String, "ShareViewController")
        let attributes = try XCTUnwrap(ext["NSExtensionAttributes"] as? [String: Any])
        let rule = try XCTUnwrap(attributes["NSExtensionActivationRule"] as? String)
        for uti in [
            "public.item", "public.data", "public.content", "public.file-url",
            "public.image", "public.movie", "public.audio", "public.plain-text", "public.url",
        ] {
            XCTAssertTrue(rule.contains(uti), uti)
        }
        XCTAssertTrue(rule.contains("@count > 0"))
        XCTAssertFalse(rule.contains("@count == 1"))
        XCTAssertFalse(rule.contains("TRUEPREDICATE"))
        let ats = share.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        XCTAssertEqual(ats?["NSAllowsLocalNetworking"] as? Bool, true)
        XCTAssertEqual(ats?["NSAllowsArbitraryLoads"] as? Bool, false)
    }

    func testWidgetExtensionIsAWidgetKitBundle() throws {
        let widget = try plugin("CodegWidget.appex")
        XCTAssertEqual(widget.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String, "app.codeg.mobile.widget")
        let ext = try XCTUnwrap(widget.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])
        XCTAssertEqual(ext["NSExtensionPointIdentifier"] as? String, "com.apple.widgetkit-extension")
    }

    private func plugin(_ name: String) throws -> Bundle {
        let root = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        return try XCTUnwrap(Bundle(url: root.appendingPathComponent(name)))
    }
}

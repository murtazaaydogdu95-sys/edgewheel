import XCTest
@testable import ConverterApp

/// The app's own identity, and the licenses it has to carry.
final class AppInfoTests: XCTestCase {
    func testNameAndBundleIDComeFromTheBuiltApp() throws {
        XCTAssertEqual(AppInfo.name, Bundle.main.executableURL?.lastPathComponent)
        XCTAssertEqual(AppInfo.bundleID, Bundle.main.bundleIdentifier)
        let appex = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.appendingPathComponent("ConverterQuickAction.appex"))
        XCTAssertEqual(Bundle(url: appex)?.bundleIdentifier, AppInfo.bundleID + ".QuickAction",
                       "an extension's ID must start with its app's")
    }

    func testBuildSettingsInInfoPlistAreFilledIn() throws {
        let data = try Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        XCTAssertFalse("\(plist)".contains("$("), "a build setting was left unexpanded")
    }

    func testAppDoesNotUseItsSourcesNames() {
        for name in ["Swivel", "TrackEdge", "Tangerine"] {
            XCTAssertFalse(AppInfo.name.localizedCaseInsensitiveContains(name))
            XCTAssertFalse(AppInfo.bundleID.localizedCaseInsensitiveContains(name))
        }
    }

    func testAppCarriesAllLicenses() throws {
        let text = try String(contentsOf: XCTUnwrap(AppInfo.noticesURL), encoding: .utf8)
        XCTAssertTrue(text.contains("Copyright (c) 2026 Jonathan Lotan"))
        XCTAssertTrue(text.contains("Copyright (c) 2026 Apurv Gupta"))
        XCTAssertTrue(text.contains("Copyright (c) 2010, Google Inc."))
        XCTAssertTrue(text.contains("GNU LIBRARY GENERAL PUBLIC LICENSE"))
        XCTAssertEqual(text.components(separatedBy: "Permission is hereby granted").count - 1, 2)
        XCTAssertEqual(text.components(separatedBy: "THE SOFTWARE IS PROVIDED \"AS IS\"").count - 1, 2)
    }
}

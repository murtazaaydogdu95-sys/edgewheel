import AppKit
import ConverterCore
import SwiftUI
import XCTest
@testable import ConverterApp

@MainActor
final class WelcomeWindowTests: XCTestCase {
    var suiteName: String!
    var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ConverterTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testShowsOnlyOnTheFirstLaunch() {
        let settings = AppSettings(defaults: defaults, loginItem: FakeLoginItem())
        let welcome = WelcomeWindowController(settings: settings, registry: .standard, defaults: defaults, showSettings: {})
        defer { welcome.close() }
        XCTAssertTrue(welcome.showIfFirstLaunch())
        XCTAssertFalse(welcome.showIfFirstLaunch())
        let later = WelcomeWindowController(settings: settings, registry: .standard, defaults: defaults, showSettings: {})
        XCTAssertFalse(later.showIfFirstLaunch(), "remembered across launches")
    }

    func testFitsASmallScreen() throws {
        let settings = AppSettings(defaults: defaults, loginItem: FakeLoginItem())
        let model = RadialMenuModel(registry: .standard)
        model.isPresented = true
        model.load([try XCTUnwrap(PracticeWheel.samplePhoto())])
        let host = NSHostingView(rootView: WelcomeView(settings: settings, wheel: model, close: {}, openSettings: {}))
        let size = host.fittingSize
        XCTAssertLessThanOrEqual(size.width, 1024)
        XCTAssertLessThanOrEqual(size.height, 680)

        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .aqua)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(AppInfo.name)/Snapshots")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("welcome.png"))
    }

    func testPracticeWheelHasItsStandardRings() throws {
        let model = RadialMenuModel(registry: .standard)
        model.load([try XCTUnwrap(PracticeWheel.samplePhoto())])
        XCTAssertEqual(model.phase, .ready)
        for mode in RingMode.allCases where mode != .favorites {
            model.setMode(mode)
            XCTAssertFalse(model.slices.isEmpty, "\(mode) ring is empty")
        }
        model.setMode(.formats)
        XCTAssertTrue(model.slices.contains { $0.title == "JPEG" })
    }
}

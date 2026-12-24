import ConverterCore
import XCTest
@testable import ConverterApp

@MainActor
final class FavoritesTests: XCTestCase {
    private var folder: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = try makeTemporaryFolder("Favorites")
        suite = "ConverterTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func model(favorites: [String], lastUsed: String? = nil) -> RadialMenuModel {
        let model = RadialMenuModel()
        model.favorites = { favorites }
        model.lastUsed = { lastUsed }
        model.setMode(.favorites)
        return model
    }

    func testOnlyFavoritesThatWorkForTheFilesShowInTheChosenOrder() throws {
        let model = model(favorites: ["action.copyPath", "video.mp4", "image.resize.1920", "image.jpeg", "no.such.thing"])
        model.load([try makeImage("photo.png", in: folder, width: 3000, height: 2000).url])
        XCTAssertEqual(model.slices.map(\.title), ["Copy Path", "Resize 1920 px", "JPEG"])
        XCTAssertEqual(model.slices.map(\.id), [0, 1, 2])
        XCTAssertFalse(model.slices.contains(where: \.isGroup))
        model.moveSelection(by: 1)
        XCTAssertEqual(model.target?.id, "action.copyPath")
        model.moveSelection(by: 1)
        XCTAssertEqual(model.target?.id, "image.resize.1920")
    }

    func testRepeatComesFirstAndOnlyWhenItFits() throws {
        let photo = try makeImage("photo.png", in: folder).url
        let fits = model(favorites: ["image.jpeg"], lastUsed: "archive.create.zip")
        fits.load([photo])
        XCTAssertEqual(fits.slices.map(\.title), ["Repeat Archive ZIP", "JPEG"])
        let doesNot = model(favorites: ["image.jpeg"], lastUsed: "pdf.split")
        doesNot.load([photo])
        XCTAssertEqual(doesNot.slices.map(\.title), ["JPEG"])
    }

    func testAnEmptyRingSaysWhatToDo() throws {
        let photo = try makeImage("photo.png", in: folder).url
        let none = model(favorites: [])
        none.load([photo])
        XCTAssertEqual(none.caption.title, "No favorites yet")
        XCTAssertEqual(none.caption.detail, "Add them in Settings")
        let other = model(favorites: ["pdf.split"])
        other.load([photo])
        XCTAssertEqual(other.caption.title, "No favorites for this")
    }

    func testSettingsKeepOrderLimitAndLastUsed() {
        let settings = AppSettings(defaults: defaults, loginItem: FakeLoginItem())
        for id in ["a", "b", "a", "c"] { settings.addFavorite(id) }
        settings.moveFavorite(at: 2, by: -1)
        settings.moveFavorite(at: 0, by: -1)
        settings.removeFavorite("b")
        settings.lastUsed = "image.jpeg"
        let reloaded = AppSettings(defaults: defaults, loginItem: FakeLoginItem())
        XCTAssertEqual(reloaded.favorites, ["a", "c"])
        XCTAssertEqual(reloaded.lastUsed, "image.jpeg")
        for number in 0..<20 { settings.addFavorite("\(number)") }
        XCTAssertEqual(settings.favorites.count, AppSettings.maximumFavorites)
    }

    func testEveryChoiceIsListedOnce() throws {
        let registry = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.registry)
        let ids = FavoriteChoice.all(in: registry).flatMap(\.choices).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(Set(["image.jpeg", "media.trim", "action.rename"]).isSubset(of: ids))
    }

    func testChoosingOnTheWheelIsRemembered() throws {
        let queue = JobQueue()
        let controller = ShiftDragController(queue: queue, environment: FakeDragEnvironment(), defaults: defaults)
        defer { controller.watcher.stop() }
        var used: [String] = []
        controller.onUse = { used.append($0) }
        controller.panel.onPick?(.action(.copyPath), [try makeImage("photo.png", in: folder)])
        XCTAssertEqual(used, ["action.copyPath"])
    }
}

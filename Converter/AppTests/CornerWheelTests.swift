import AppKit
import Carbon.HIToolbox
import ConverterCore
import EdgeInputCore
import XCTest
@testable import ConverterApp

@MainActor
final class FakeFinder: FinderSelecting {
    var isFinderActive = true
    var automation = AutomationStatus.allowed
    var answer = AutomationStatus.allowed
    var result: Result<[URL], Error> = .success([])
    var delay: UInt64 = 0
    var asked = 0
    func status() async -> AutomationStatus { automation }
    func requestPermission() async -> AutomationStatus {
        asked += 1
        automation = answer
        return answer
    }
    func selection() async throws -> [URL] {
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        return try result.get()
    }
}

@MainActor
func makeCorner(edges: EdgeController, panel: RadialPanel? = nil,
                showMessage: @escaping (String) -> Void = { _ in }) -> (controller: CornerWheelController, finder: FakeFinder, panel: RadialPanel) {
    let finder = FakeFinder(), panel = panel ?? RadialPanel(model: RadialMenuModel())
    return (CornerWheelController(edges: edges, panel: panel, finder: finder, pointer: { CGPoint(x: 600, y: 500) },
                                  showMessage: showMessage), finder, panel)
}

@MainActor
final class CornerWheelTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var folder: URL!
    private var photo: URL!
    private var edges: EdgeController!
    private var input: FakeEdgeInput!
    private var permission: FakeAccessibility!
    private var corner: CornerWheelController!
    private var finder: FakeFinder!
    private var panel: RadialPanel!
    private var messages: [String] = []
    private var picked: [(String, [String])] = []

    override func setUp() async throws {
        suite = "CornerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        folder = try makeTemporaryFolder("Corner")
        photo = try makeImage("photo.png", in: folder).url
        messages = []
        picked = []
        (edges, input, permission) = makeEdges(defaults: defaults)
        (corner, finder, panel) = makeCorner(edges: edges, showMessage: { [unowned self] in messages.append($0) })
        panel.onPick = { [unowned self] target, inputs in picked.append((target.id, inputs.map(\.url.lastPathComponent))) }
        panel.dropView.pointer = { nil } // not wherever the real one is
        finder.result = .success([photo])
        edges.activate()
    }

    override func tearDown() async throws {
        panel.orderOut(nil)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func open() async {
        input.onOpenWheel?()
        await corner.work?.value
    }

    private func point(slice: Int) -> CGPoint {
        let g = panel.model.geometry
        let angle = g.centerAngle(ofSlice: slice, count: panel.model.slices.count)
        let r = (g.innerRadius + g.outerRadius) / 2
        return CGPoint(x: r * CGFloat(sin(angle)), y: r * CGFloat(cos(angle)))
    }

    private func press(_ keys: Int...) {
        for key in keys { panel.dropView.press(keyCode: UInt16(key)) }
    }

    // MARK: Opening

    func testOpensAtOnceOnConvertAndFillsLater() async {
        finder.delay = 50_000_000
        let start = Date()
        input.onOpenWheel?()
        XCTAssertTrue(panel.isVisible)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
        XCTAssertEqual(panel.model.phase, .waiting)
        await corner.work?.value
        XCTAssertEqual(panel.model.phase, .ready)
        XCTAssertEqual(panel.model.mode, .formats)
        XCTAssertEqual(panel.inputMode, .click)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertEqual(messages, [])
    }

    func testTenFiles() async throws {
        let files = try (0..<10).map { try makeImage("\($0) é 🎉 '\".png", in: folder).url }
        finder.result = .success(files)
        await open()
        XCTAssertEqual(panel.model.inputs.count, 10)
        panel.dropView.click(at: point(slice: 0))
        XCTAssertEqual(picked.first?.1.count, 10)
    }

    func testASelectionThatArrivesAfterClosingIsIgnored() async {
        finder.delay = 50_000_000
        input.onOpenWheel?()
        press(kVK_Escape)
        await corner.work?.value
        XCTAssertNotEqual(panel.model.phase, .ready)
        XCTAssertEqual(messages, [])
    }

    func testReasonsNotToOpen() async {
        finder.isFinderActive = false
        await open()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(messages.count, 1)

        finder.isFinderActive = true
        for result in [Result<[URL], Error>.success([]), .failure(FinderSelectionError.timedOut),
                       .failure(FinderSelectionError.notAllowed), .failure(FinderSelectionError.failed(-1728))] {
            messages = []
            finder.result = result
            await open()
            XCTAssertEqual(messages.count, 1, "\(result)")
            XCTAssertFalse(panel.canBecomeKey, "closing")
            panel.orderOut(nil)
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        XCTAssertTrue(picked.isEmpty)
    }

    // MARK: Permission

    func testDeniedAccessExplainsAndNeverAsksAgain() async {
        finder.automation = .denied
        for _ in 0..<3 {
            await open()
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        XCTAssertEqual(messages.count, 3)
        XCTAssertTrue(messages[0].contains("Settings"))
        XCTAssertEqual(finder.asked, 0)
        XCTAssertEqual(corner.automation, .denied)
    }

    func testAsksOnFirstUseIfItHasNotYet() async {
        finder.automation = .notAskedYet
        await open()
        XCTAssertEqual(finder.asked, 1)
        XCTAssertNotEqual(panel.model.phase, .ready)
    }

    func testCornerNeedsNoAccessibilityAndIsSeparateFromTheEdges() async {
        XCTAssertFalse(input.running, "off by default")
        corner.setEnabled(true)
        await corner.work?.value
        XCTAssertTrue(input.running && input.cornerOn)
        XCTAssertFalse(input.edgesOn)
        XCTAssertEqual(permission.asked, 0)
        XCTAssertEqual(edges.cornerStatus, .running)

        edges.setEnabled(true)
        XCTAssertEqual(edges.status, .needsAccessibility)
        XCTAssertTrue(input.running, "the corner keeps working")
        corner.setEnabled(false)
        XCTAssertFalse(input.running)
    }

    func testRealErrorCodes() {
        XCTAssertEqual(FinderSelection.error(for: -1743), .notAllowed)
        XCTAssertEqual(FinderSelection.error(for: -1712), .timedOut)
        XCTAssertEqual(FinderSelection.status(for: 0), .allowed)
        XCTAssertEqual(FinderSelection.status(for: -1743), .denied)
        XCTAssertEqual(FinderSelection.status(for: -1744), .notAskedYet)
    }

    func testReadsOneFileOrAList() {
        let one = NSAppleEventDescriptor(fileURL: photo)
        XCTAssertEqual(FinderSelection.urls(in: one).map(\.lastPathComponent), ["photo.png"])
        let list = NSAppleEventDescriptor.list()
        list.insert(one, at: 1)
        list.insert(NSAppleEventDescriptor(fileURL: folder), at: 2)
        XCTAssertEqual(FinderSelection.urls(in: list).count, 2)
        XCTAssertEqual(FinderSelection.urls(in: .list()), [])
    }

    func testAppMayAskFinder() throws {
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSAppleEventsUsageDescription"))
        let task = try XCTUnwrap(SecTaskCreateFromSelf(nil))
        XCTAssertEqual(SecTaskCopyValueForEntitlement(task, "com.apple.security.automation.apple-events" as CFString, nil) as? Bool, true)
    }

    // MARK: Clicking

    func testClickingASliceConvertsTheSelection() async {
        await open()
        let expected = panel.model.slices[0].converter?.id
        panel.dropView.click(at: point(slice: 0))
        XCTAssertEqual(picked.map(\.0), [expected])
        XCTAssertEqual(picked.first?.1, ["photo.png"])
        panel.dropView.click(at: point(slice: 0))
        XCTAssertEqual(picked.count, 1, "the wheel is closing")
    }

    func testCentreAndOutsideCancel() async {
        for point in [CGPoint.zero, CGPoint(x: 0, y: panel.model.geometry.panelSide / 2 - 1)] {
            await open()
            XCTAssertTrue(panel.canBecomeKey)
            panel.dropView.click(at: point)
            XCTAssertFalse(panel.canBecomeKey, "closing")
            try? await Task.sleep(nanoseconds: 220_000_000)
            XCTAssertFalse(panel.isVisible)
        }
        XCTAssertTrue(picked.isEmpty)
    }

    func testFilesArrivingUnderARestingPointerSelectItsSlice() async {
        let half = panel.model.geometry.panelSide / 2
        panel.dropView.pointer = { NSPoint(x: half, y: half + 100) }
        await open()
        XCTAssertEqual(panel.model.hit, .slice(0))
    }

    func testClickingAGroupOpensItAndAMemberIsChosen() async throws {
        await open()
        panel.model.setMode(.tools)
        let group = try XCTUnwrap(panel.model.slices.first { $0.isGroup })
        panel.dropView.click(at: point(slice: group.id))
        XCTAssertEqual(panel.model.openGroup, group.id)
        XCTAssertTrue(picked.isEmpty)
        let g = panel.model.geometry
        let angle = g.subCenterAngle(member: 1, members: group.members.count, parent: group.id, count: panel.model.slices.count)
        let r = (g.subInnerRadius + g.subOuterRadius) / 2
        panel.dropView.click(at: CGPoint(x: r * CGFloat(sin(angle)), y: r * CGFloat(cos(angle))))
        XCTAssertEqual(picked.map(\.0), [group.members[1].id])
    }

    func testAnEarlyClickOnTheRingWaitsForTheFiles() async {
        finder.delay = 50_000_000
        input.onOpenWheel?()
        panel.dropView.click(at: CGPoint(x: 0, y: 100))
        await corner.work?.value
        XCTAssertEqual(panel.model.phase, .ready)
    }

    // MARK: Keys

    func testArrowsAndReturn() async {
        await open()
        press(kVK_Return)
        XCTAssertTrue(picked.isEmpty && panel.canBecomeKey, "nothing selected yet")
        press(kVK_RightArrow)
        XCTAssertEqual(panel.model.hit, .slice(0))
        press(kVK_LeftArrow)
        XCTAssertEqual(panel.model.hit, .slice(panel.model.slices.count - 1), "wraps around")
        press(kVK_RightArrow, kVK_RightArrow)
        let expected = panel.model.slices[1].converter?.id
        press(kVK_Return)
        XCTAssertEqual(picked.map(\.0), [expected])
    }

    func testReturnOpensAGroupAndArrowsMoveInside() async throws {
        await open()
        panel.model.setMode(.tools)
        let group = try XCTUnwrap(panel.model.slices.first { $0.isGroup })
        for _ in 0...group.id { press(kVK_RightArrow) }
        press(kVK_Return)
        XCTAssertEqual(panel.model.openGroup, group.id)
        XCTAssertEqual(panel.model.hit, .subSlice(0))
        press(kVK_RightArrow, kVK_Return)
        XCTAssertEqual(picked.map(\.0), [group.members[1].id])
    }

    func testEscapeAndOtherKeysClose() async {
        for key in [kVK_Escape, kVK_ANSI_A] {
            await open()
            press(key)
            XCTAssertFalse(panel.canBecomeKey)
            try? await Task.sleep(nanoseconds: 220_000_000)
            XCTAssertFalse(panel.isVisible)
        }
        XCTAssertTrue(picked.isEmpty)
    }

    func testUpAndDownSwitchRings() async {
        await open()
        press(kVK_DownArrow)
        XCTAssertEqual(panel.model.mode, .tools)
        press(kVK_UpArrow)
        XCTAssertEqual(panel.model.mode, .formats)
    }

    // MARK: Drag mode is unchanged

    func testDragModeNeverTakesTheKeyboardOrClicks() async {
        panel.show(.formats, at: CGPoint(x: 600, y: 500))
        XCTAssertEqual(panel.inputMode, .drag)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.dropView.acceptsFirstResponder)
        panel.model.load([photo])
        panel.dropView.click(at: point(slice: 0))
        XCTAssertTrue(picked.isEmpty)
        XCTAssertTrue(panel.isVisible)
    }

    func testDraggingAfterACornerWheelGoesBackToDragMode() async {
        await open()
        press(kVK_Escape)
        panel.show(.tools, at: CGPoint(x: 600, y: 500))
        XCTAssertFalse(panel.canBecomeKey)
        try? await Task.sleep(nanoseconds: 220_000_000)
        XCTAssertTrue(panel.isVisible, "the old fade-out must not close it")
        XCTAssertEqual(panel.model.mode, .tools)
    }
}

import AppKit
import CMultitouch
import EdgeInputCore
import XCTest
@testable import ConverterApp

@MainActor
final class FakeEdgeInput: EdgeInput {
    var onDevicesChanged: (([InputDevice]) -> Void)?
    var onOpenWheel: (() -> Void)?
    var edgesOn = false
    var cornerOn = false
    var loads = true
    var running = false
    var interruptions = 0
    func start() -> Bool { running = loads; return loads }
    func stop() { running = false }
    func interrupt() { interruptions += 1 }
}

@MainActor
final class FakeAccessibility: AccessibilityPermission {
    var isGranted = false
    var onChange: (() -> Void)?
    var asked = 0
    func ask() { asked += 1 }
    func openSystemSettings() {}
}

@MainActor
final class FakeCursor: CursorFreezing {
    var frozen = false
    var installed = false
    func install() -> Bool { installed = true; return true }
    func uninstall() { end(); installed = false }
    func begin() { frozen = true }
    func end() { frozen = false }
}

@MainActor
func makeEdges(defaults: UserDefaults) -> (controller: EdgeController, input: FakeEdgeInput, permission: FakeAccessibility) {
    let input = FakeEdgeInput(), permission = FakeAccessibility()
    return (EdgeController(settings: EdgeSettings(defaults: defaults), cornerSettings: CornerWheelSettings(defaults: defaults),
                           input: input, permission: permission), input, permission)
}

@MainActor
final class EdgeControllerTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "EdgeTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testNothingRunsOrAsksUntilTurnedOn() {
        let (edges, input, permission) = makeEdges(defaults: defaults)
        permission.isGranted = true
        edges.activate()
        XCTAssertEqual(edges.status, .off)
        XCTAssertFalse(input.running)
        XCTAssertEqual(permission.asked, 0)
    }

    func testAsksForAccessibilityOnlyOnceEver() {
        let (edges, input, permission) = makeEdges(defaults: defaults)
        edges.activate()
        edges.setEnabled(true)
        XCTAssertEqual(edges.status, .needsAccessibility)
        edges.setEnabled(false)
        edges.setEnabled(true)
        edges.refresh()
        XCTAssertEqual(permission.asked, 1)
        XCTAssertFalse(input.running)

        let (relaunched, _, laterPermission) = makeEdges(defaults: defaults)
        relaunched.activate()
        XCTAssertEqual(relaunched.status, .needsAccessibility)
        XCTAssertEqual(laterPermission.asked, 0)
    }

    func testFollowsThePermission() {
        let (edges, input, permission) = makeEdges(defaults: defaults)
        edges.activate()
        edges.setEnabled(true)
        permission.isGranted = true
        permission.onChange?()
        XCTAssertEqual(edges.status, .running)
        XCTAssertTrue(input.running)
        permission.isGranted = false
        permission.onChange?()
        XCTAssertEqual(edges.status, .needsAccessibility)
        XCTAssertFalse(input.running)
    }

    func testMissingMultitouchSupportIsReported() {
        let (edges, input, permission) = makeEdges(defaults: defaults)
        permission.isGranted = true
        input.loads = false
        edges.activate()
        edges.setEnabled(true)
        XCTAssertEqual(edges.status, .unavailable)
    }

    func testTurningOffAndQuittingStopTheInput() {
        let (edges, input, permission) = makeEdges(defaults: defaults)
        permission.isGranted = true
        edges.activate()
        edges.setEnabled(true)
        edges.setEnabled(false)
        XCTAssertFalse(input.running)
        edges.setEnabled(true)
        edges.shutDown()
        XCTAssertFalse(input.running)
        XCTAssertTrue(edges.isEnabled, "still on at the next launch")
    }

    func testSleepInterruptsAGesture() {
        let (edges, input, _) = makeEdges(defaults: defaults)
        edges.activate()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(input.interruptions, 1)
    }

    func testSettingsAreSavedUnderTheirPrefix() {
        let settings = EdgeSettings(defaults: defaults)
        settings.enabled = true
        settings.edgeWidth = 0.12
        settings.haptics = .strong
        settings.swapSides = true
        let keys = Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? [])
        XCTAssertFalse(keys.isEmpty)
        XCTAssertTrue(keys.allSatisfy { $0.hasPrefix("edge.") }, "\(keys)")
        let again = EdgeSettings(defaults: defaults)
        XCTAssertTrue(again.enabled && again.swapSides)
        XCTAssertEqual(again.edgeWidth, 0.12)
        XCTAssertEqual(again.haptics, .strong)
    }

    func testDamagedSettingsStayInRange() {
        defaults.set(9.0, forKey: "edge.edgeWidth")
        defaults.set(-1.0, forKey: "edge.sensitivity")
        let settings = EdgeSettings(defaults: defaults)
        XCTAssertEqual(settings.edgeWidth, 0.16)
        XCTAssertEqual(settings.sensitivity, 0.5)
    }
}

/// Frames in, media keys and cursor state out. No real devices or keys.
@MainActor
final class TouchControllerTests: XCTestCase {
    private var suite = ""
    private var settings: EdgeSettings!
    private var cursor: FakeCursor!
    private var controller: TouchController!
    private var keys: [MediaKey] = []
    private var blocked = false
    private var time = 0.0

    override func setUp() async throws {
        suite = "TouchTests-\(UUID().uuidString)"
        settings = EdgeSettings(defaults: UserDefaults(suiteName: suite)!)
        cursor = FakeCursor()
        keys = []
        blocked = false
        controller = TouchController(settings: settings, cursor: cursor, isBlocked: { [unowned self] in blocked },
                                     press: { [unowned self] key, _ in keys.append(key) }, flags: { [] })
        controller.edgesOn = true
        controller.use([InputDevice(index: 0, surface: .trackpad), InputDevice(index: 1, surface: .magicMouse)])
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func frame(_ point: (x: Double, y: Double)?, device: Int32 = 0) {
        time += 0.01
        controller.handle(device: device, touches: point.map { [EdgeTouch(id: 1, x: $0.x, y: $0.y)] } ?? [], time: time)
    }

    private func slide(x: Double, from start: Double, to end: Double, device: Int32 = 0) {
        for step in 0...20 { frame((x, start + (end - start) * Double(step) / 20), device: device) }
    }

    func testEdgesPressTheRightKeys() {
        slide(x: 0.97, from: 0.2, to: 0.6)
        frame(nil)
        XCTAssertEqual(Set(keys), [.soundUp])
        keys = []
        slide(x: 0.03, from: 0.8, to: 0.4)
        frame(nil)
        XCTAssertEqual(Set(keys), [.brightnessDown])
    }

    func testCursorIsFrozenOnlyDuringASlide() {
        slide(x: 0.97, from: 0.2, to: 0.6)
        XCTAssertTrue(cursor.frozen)
        frame(nil)
        XCTAssertFalse(cursor.frozen)
    }

    func testAMouseButtonOrTheWheelStopsASlideAndFreesTheCursor() {
        slide(x: 0.97, from: 0.2, to: 0.5)
        XCTAssertTrue(cursor.frozen)
        blocked = true
        frame((0.97, 0.5))
        XCTAssertFalse(cursor.frozen)
        keys = []
        slide(x: 0.97, from: 0.5, to: 0.9)
        blocked = false
        slide(x: 0.97, from: 0.9, to: 0.2)
        XCTAssertEqual(keys, [], "not until the finger lifts")
        frame(nil)
        slide(x: 0.97, from: 0.2, to: 0.6)
        XCTAssertFalse(keys.isEmpty)
    }

    func testInterruptStopAndNewDevicesFreeTheCursor() {
        let endings: [(String, () -> Void)] = [
            ("interrupt", { [controller] in controller!.interrupt() }),
            ("stop", { [controller] in controller!.stop() }),
            ("stall", { [controller] in controller!.checkForStall(now: ProcessInfo.processInfo.systemUptime + 1) }),
        ]
        for (name, end) in endings {
            controller.use([InputDevice(index: 0, surface: .trackpad)])
            slide(x: 0.97, from: 0.2, to: 0.6)
            XCTAssertTrue(cursor.frozen, name)
            end()
            XCTAssertFalse(cursor.frozen, name)
        }
    }

    func testARestingFingerIsNotAStall() {
        slide(x: 0.97, from: 0.2, to: 0.6)
        controller.checkForStall()
        XCTAssertTrue(cursor.frozen)
    }

    func testMagicMouseOnlyWhenAsked() {
        slide(x: 0.97, from: 0.6, to: 0.95, device: 1)
        frame(nil, device: 1)
        XCTAssertEqual(keys, [])
        settings.magicMouse = true
        slide(x: 0.97, from: 0.6, to: 0.95, device: 1)
        XCTAssertFalse(keys.isEmpty)
    }

    func testCursorIsLeftAloneWhenThatSettingIsOff() {
        settings.freezeCursor = false
        slide(x: 0.97, from: 0.2, to: 0.6)
        XCTAssertFalse(cursor.frozen)
        XCTAssertFalse(keys.isEmpty)
    }

    func testFramesFromAnotherThreadReachTheMainActor() async throws {
        let context = UInt(bitPattern: Unmanaged.passUnretained(controller!).toOpaque())
        await Task.detached {
            for step in 0...20 {
                var touch = LMTTouch()
                touch.identifier = 1
                touch.state = 4
                touch.normalized.position = LMTPoint(x: 0.97, y: 0.2 + Float(step) / 50)
                frameHandler(0, &touch, 1, Double(step) / 100, UnsafeMutableRawPointer(bitPattern: context))
            }
        }.value
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(Set(keys), [.soundUp])
        XCTAssertTrue(cursor.frozen)
    }

    func testRealDevicesStartAndStopRepeatedly() throws {
        try XCTSkipUnless(LMTLoad(), "MultitouchSupport isn't available here")
        for _ in 0..<3 {
            XCTAssertTrue(controller.start())
            XCTAssertTrue(cursor.installed)
            controller.stop()
            XCTAssertFalse(cursor.installed)
            XCTAssertTrue(controller.devices.isEmpty)
        }
    }

    func testShowingTheWheelTellsTheEdges() {
        let panel = RadialPanel(model: RadialMenuModel())
        slide(x: 0.97, from: 0.2, to: 0.6)
        panel.onShow = { [controller] in controller!.interrupt() }
        panel.show(.formats, at: CGPoint(x: 400, y: 400))
        defer { panel.orderOut(nil) }
        XCTAssertFalse(cursor.frozen)
    }
}

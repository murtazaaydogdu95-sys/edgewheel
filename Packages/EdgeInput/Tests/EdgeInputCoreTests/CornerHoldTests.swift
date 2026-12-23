import XCTest
@testable import EdgeInputCore

final class CornerHoldTests: XCTestCase {
    private let engine = EdgeGestureEngine()
    private var time = 0.0

    override func setUp() {
        engine.config.cornerHold = true
    }

    /// Rests a finger for `duration`, optionally drifting, then lifts it.
    private func hold(_ x: Double = 0.05, _ y: Double = 0.95, for duration: Double = 0.6, drift: Double = 0,
                      fingers: Int = 1, gate: Bool = true, blocked: Bool = false) -> [EdgeAction] {
        var actions: [EdgeAction] = []
        for step in 0...60 {
            let part = Double(step) / 60
            let touches = (0..<fingers).map { EdgeTouch(id: $0, x: x + drift * part + Double($0) * 0.2, y: y) }
            actions += engine.process(touches: touches, time: time + duration * part, gateOpen: gate, blocked: blocked)
        }
        time += duration + 0.01
        actions += engine.process(touches: [], time: time)
        time += 1
        return actions
    }

    func testRestingInTheTopLeftCornerOpensTheWheelOnce() {
        XCTAssertEqual(hold(for: 2), [.openWheel])
        XCTAssertEqual(hold(), [.openWheel], "and again after lifting")
    }

    func testOpensWhileTheFingerStillRests() {
        XCTAssertEqual(engine.process(touches: [EdgeTouch(id: 1, x: 0.05, y: 0.95)], time: 0), [])
        XCTAssertEqual(engine.process(touches: [EdgeTouch(id: 1, x: 0.05, y: 0.95)], time: 0.39), [])
        XCTAssertEqual(engine.process(touches: [EdgeTouch(id: 1, x: 0.05, y: 0.95)], time: 0.4), [.openWheel])
    }

    func testTapsAndDoubleTapsDoNothing() {
        XCTAssertEqual(hold(for: 0.1), [])
        time -= 0.9
        XCTAssertEqual(hold(for: 0.1), [])
        XCTAssertEqual(hold(for: 0.35), [])
    }

    func testZoneBounds() {
        XCTAssertEqual(hold(0.15, 0.8), [.openWheel])
        XCTAssertEqual(hold(0.16, 0.95), [])
        XCTAssertEqual(hold(0.05, 0.79), [])
        XCTAssertEqual(hold(0.95, 0.95), [], "top right")
    }

    func testMovingOrMoreFingersCancel() {
        XCTAssertEqual(hold(drift: 0.05, fingers: 1), [])
        XCTAssertEqual(hold(fingers: 2), [])
    }

    func testMouseButtonOrOpenWheelBlocksIt() {
        XCTAssertEqual(hold(blocked: true), [])
    }

    func testSwappingSidesDoesNotMoveTheCorner() {
        engine.config.swapSides = true
        XCTAssertEqual(hold(), [.openWheel])
        XCTAssertEqual(hold(0.95, 0.95), [])
    }

    func testNotOnMagicMouseOrWhenOff() {
        engine.config.surface = .magicMouse
        XCTAssertEqual(hold(), [])
        engine.config.surface = .trackpad
        engine.config.cornerHold = false
        XCTAssertEqual(hold(), [])
    }

    func testWorksWithTheEdgesOffAndWithoutTheirModifier() {
        XCTAssertEqual(hold(gate: false), [.openWheel])
        engine.config.edges = false
        XCTAssertEqual(hold(), [.openWheel])
    }

    func testEdgesOffMeansNoSlidesTapsOrSwipes() {
        engine.config.edges = false
        for step in 0...20 {
            XCTAssertEqual(engine.process(touches: [EdgeTouch(id: 1, x: 0.97, y: 0.2 + Double(step) / 40)], time: Double(step) / 100), [])
        }
    }

    func testSlidingDownFromTheCornerStillChangesBrightness() {
        var actions: [EdgeAction] = []
        for step in 0...20 {
            actions += engine.process(touches: [EdgeTouch(id: 1, x: 0.03, y: 0.95 - Double(step) / 40)], time: Double(step) / 100)
        }
        for _ in 0..<10 { actions += engine.process(touches: [EdgeTouch(id: 1, x: 0.03, y: 0.45)], time: 2) }
        XCTAssertEqual(actions.first, .slideBegan(.brightness))
        XCTAssertFalse(actions.contains(.openWheel))
    }
}

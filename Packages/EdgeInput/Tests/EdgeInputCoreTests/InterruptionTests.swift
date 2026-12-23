import XCTest
@testable import EdgeInputCore

/// Edges must do nothing while a mouse button is down or the wheel is open.
final class InterruptionTests: XCTestCase {
    private let engine = EdgeGestureEngine()
    private var time = 0.0

    private func frame(_ y: Double?, x: Double = 0.97, id: Int = 1, blocked: Bool = false) -> [EdgeAction] {
        time += 0.01
        return engine.process(touches: y.map { [EdgeTouch(id: id, x: x, y: $0)] } ?? [], time: time, blocked: blocked)
    }

    private func slide(from start: Double, to end: Double, x: Double = 0.97, blocked: Bool = false) -> [EdgeAction] {
        (0...20).flatMap { frame(start + (end - start) * Double($0) / 20, x: x, blocked: blocked) }
    }

    func testDraggingAlongEitherEdgeDoesNothing() {
        for x in [0.03, 0.97] {
            XCTAssertEqual(slide(from: 0.2, to: 0.9, x: x, blocked: true), [])
            XCTAssertEqual(frame(nil), [])
        }
    }

    func testBlockingEndsARunningSlideOnce() {
        XCTAssertEqual(slide(from: 0.2, to: 0.5).first, .slideBegan(.volume))
        XCTAssertEqual(frame(0.5, blocked: true), [.slideEnded])
        XCTAssertEqual(slide(from: 0.5, to: 0.9, blocked: true), [])
    }

    func testAfterBlockingAllFingersMustLiftFirst() {
        _ = slide(from: 0.2, to: 0.5)
        _ = frame(0.5, blocked: true)
        XCTAssertEqual(slide(from: 0.5, to: 0.9), [], "same finger, button released")
        XCTAssertEqual(frame(nil), [])
        XCTAssertEqual(slide(from: 0.2, to: 0.5).first, .slideBegan(.volume), "a new touch works again")
    }

    func testAnotherFingerWithoutALiftStaysBlocked() {
        _ = frame(0.2, blocked: true)
        for step in 0...20 { XCTAssertEqual(frame(0.2 + Double(step) / 40, id: 2), []) }
    }

    func testInterruptBetweenFrames() {
        _ = slide(from: 0.2, to: 0.5)
        XCTAssertEqual(engine.interrupt(), [.slideEnded])
        XCTAssertEqual(engine.interrupt(), [], "only once")
        XCTAssertEqual(slide(from: 0.5, to: 0.9), [])
    }

    func testInterruptWithoutFingersDoesNotSwallowTheNextGesture() {
        XCTAssertEqual(engine.interrupt(), [])
        XCTAssertEqual(slide(from: 0.2, to: 0.5).first, .slideBegan(.volume))
    }

    func testClickingInTheCornerIsNotATap() {
        // Pressing the trackpad down twice in the corner: two clicks, no mute.
        for _ in 0..<2 {
            XCTAssertEqual(frame(0.95), [])
            XCTAssertEqual(frame(0.95, blocked: true), [])
            XCTAssertEqual(frame(0.95), [])
            XCTAssertEqual(frame(nil), [])
        }
    }

    func testBlockingForgetsAnEarlierTap() {
        _ = frame(0.95); _ = frame(nil)
        _ = frame(nil, blocked: true)
        _ = frame(0.95)
        XCTAssertEqual(frame(nil), [], "one tap before and one after isn't a double tap")
    }

    func testTwoFingersNeverStartASlide() {
        for step in 0...20 {
            time += 0.01
            let y = 0.2 + Double(step) / 40
            XCTAssertEqual(engine.process(touches: [EdgeTouch(id: 1, x: 0.97, y: y), EdgeTouch(id: 2, x: 0.8, y: y)], time: time), [])
        }
    }
}

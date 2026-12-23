import AppKit

/// Holds the pointer still during an edge slide. Swappable for tests.
@MainActor
protocol CursorFreezing: AnyObject {
    /// Creates what's needed to freeze. Fails without Accessibility.
    @discardableResult func install() -> Bool
    /// Releases the pointer and removes everything.
    func uninstall()
    func begin()
    /// Always safe to call; does nothing when the pointer isn't frozen.
    func end()
}

/// Keeps the pointer still and hidden while a finger slides along an edge.
///
/// The trackpad keeps sending pointer movement during a slide. An event tap
/// drops those events and pins the cursor where the slide began. The tap is
/// switched on only during a slide, so at any other time no event passes
/// through this app.
@MainActor
final class CursorFreeze: CursorFreezing {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var frozenAt: CGPoint?

    func install() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: cursorFreezeCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        CGEvent.tapEnable(tap: port, enable: false)
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        tap = port
        self.source = source
        return true
    }

    func uninstall() {
        end()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func begin() {
        guard let tap, frozenAt == nil, let point = CGEvent(source: nil)?.location else { return }
        frozenAt = point
        CGEvent.tapEnable(tap: tap, enable: true)
        CGAssociateMouseAndMouseCursorPosition(0)
        CursorVisibility.allowInBackground()
        CGDisplayHideCursor(CGMainDisplayID())
    }

    func end() {
        guard frozenAt != nil else { return }
        frozenAt = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS found the tap too slow. Give the pointer back rather than insist.
            end()
            return Unmanaged.passUnretained(event)
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            // A drag always wins over a slide.
            end()
            return Unmanaged.passUnretained(event)
        default:
            guard let point = frozenAt else { return Unmanaged.passUnretained(event) }
            if type != .scrollWheel { CGWarpMouseCursorPosition(point) }
            return nil
        }
    }
}

private func cursorFreezeCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    // The tap's source is on the main run loop, so this always runs on the
    // main thread; none of these values leave it.
    nonisolated(unsafe) let event = event
    nonisolated(unsafe) let refcon2 = refcon
    nonisolated(unsafe) var result: Unmanaged<CGEvent>?
    MainActor.assumeIsolated {
        result = Unmanaged<CursorFreeze>.fromOpaque(refcon2).takeUnretainedValue().handle(type, event)
    }
    return result
}

/// A background app may only hide the cursor after it sets this WindowServer property.
private enum CursorVisibility {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let done: Void = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
              let connection = dlsym(handle, "_CGSDefaultConnection"),
              let property = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(connection, to: DefaultConnection.self)()
        _ = unsafeBitCast(property, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    static func allowInBackground() { _ = done }
}

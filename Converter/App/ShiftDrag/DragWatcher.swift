import AppKit
import os

/// What the drag watcher reads from the system. Swappable so tests can play
/// back a drag without touching the real mouse or pasteboard.
@MainActor
protocol DragEnvironment: AnyObject {
    var isMouseButtonDown: Bool { get }
    /// Goes up whenever any app starts a new drag.
    var dragChangeCount: Int { get }
    /// The current drag carries file URLs. Reads pasteboard *types* only,
    /// never contents.
    var dragHasFileURLs: Bool { get }
    /// Modifier keys held right now.
    var pressedKeys: Set<ModifierKey> { get }
    /// Screen coordinates, origin bottom-left.
    var mouseLocation: CGPoint { get }
    /// Finder (including the desktop) is the active app.
    var isFinderActive: Bool { get }
    /// Seconds on a clock that only goes forward.
    var now: TimeInterval { get }
}

/// Spots another app's file drag and tells the wheel when to open and
/// which ring to show.
///
/// macOS has no "a drag started" notification, so the watcher infers it
/// without any permission prompt:
/// 1. A global `.leftMouseDown` monitor (mouse monitors need no
///    Accessibility or Input Monitoring) arms the watcher and notes the drag
///    pasteboard's `changeCount`.
/// 2. While the button stays down it polls, at 60 Hz, the pressed buttons,
///    `changeCount` and `NSEvent.modifierFlags`. None of these needs a
///    permission, unlike a global `.flagsChanged` monitor.
/// 3. A new `changeCount` with file URLs means a file drag. *Tapping* a
///    mapped key after that (Shift, Command, Control by default) opens that
///    key's ring; keys already held when the drag began don't count, so a
///    Shift- or Command-click selection doesn't open the wheel by itself.
///    Another key switches rings. The wheel stays open until the drop.
/// 4. Or, in Finder: with Shift down, pressing a file and holding still opens
///    the wheel before the drag starts. Moving then starts Finder's own drag,
///    which brings the files to the wheel. Only Shift does this: Control-press
///    opens Finder's context menu and Command-press changes the selection.
///
/// Polling only runs while a mouse button is held, so the idle cost is nil.
@MainActor
final class DragWatcher {
    /// How long, and how still, a Shift-press must be to open the wheel.
    static let holdDuration: TimeInterval = 0.4
    static let holdSlop: CGFloat = 5

    enum State: Equatable {
        case idle
        /// Button down; waiting to see whether a drag starts.
        case armed(baseline: Int)
        /// A drag without files (text, images from a browser): ignored.
        case ignoring
        /// A file drag, wheel not open yet.
        case dragging
        case showingMenu(RingMode)
    }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { log.notice("state: \(String(describing: self.state), privacy: .public)") } }
    }

    /// Open the wheel on this ring, centred on this screen point.
    var onShowMenu: ((RingMode, CGPoint) -> Void)?
    /// Switch the open wheel to another ring.
    var onSwitchMode: ((RingMode) -> Void)?
    /// Watching stopped while the wheel was open.
    var onHideMenu: (() -> Void)?
    /// The mouse button came up while the wheel was open.
    var onDragEnded: (() -> Void)?
    /// Which key opens which ring (read on every tap, so settings apply at once).
    var ringKeys: () -> RingKeys = { .standard }

    private let environment: DragEnvironment
    private let usesTimer: Bool
    private var timer: Timer?
    private var monitor: Any?
    /// Keys held at the previous poll, to spot new taps.
    private var heldKeys: Set<ModifierKey> = []
    private var lastPoll: TimeInterval = 0
    /// When and where the button went down; nil once the pointer moved too
    /// far for a hold.
    private var press: (time: TimeInterval, location: CGPoint)?
    private let log = Logger(subsystem: AppInfo.bundleID, category: "shift-drag")

    init(environment: DragEnvironment, usesTimer: Bool = true) {
        self.environment = environment
        self.usesTimer = usesTimer
    }

    var isRunning: Bool { monitor != nil }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        }
        log.notice("watching drags (global monitor installed: \(self.monitor != nil, privacy: .public))")
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if case .showingMenu = state { onHideMenu?() }
        state = .idle
        stopPolling()
    }

    /// A mouse button went down in another app.
    func mouseDown() {
        state = .armed(baseline: environment.dragChangeCount)
        press = (environment.now, environment.mouseLocation)
        startPolling()
    }

    /// One poll of the system state.
    func tick() {
        let env = environment
        guard env.isMouseButtonDown else {
            if case .showingMenu = state { onDragEnded?() }
            state = .idle
            stopPolling()
            return
        }
        let held = env.pressedKeys
        logPoll(held: held)
        let tapped = held.subtracting(heldKeys)
        heldKeys = held

        switch state {
        case .idle:
            stopPolling()
        case .armed(let baseline):
            guard env.dragChangeCount != baseline else {
                if let mode = heldPressMode(held) {
                    state = .showingMenu(mode)
                    onShowMenu?(mode, env.mouseLocation)
                }
                return
            }
            state = env.dragHasFileURLs ? .dragging : .ignoring
            heldKeys = held // keys down when the drag began don't open anything
        case .ignoring:
            break
        case .dragging:
            if let mode = mode(for: tapped) {
                state = .showingMenu(mode)
                onShowMenu?(mode, env.mouseLocation)
            }
        case .showingMenu(let current):
            if let mode = mode(for: tapped), mode != current {
                state = .showingMenu(mode)
                onSwitchMode?(mode)
            }
        }
    }

    /// The ring to open for a still Shift-press in Finder, once it's long enough.
    private func heldPressMode(_ held: Set<ModifierKey>) -> RingMode? {
        guard let press else { return nil }
        let point = environment.mouseLocation
        guard hypot(point.x - press.location.x, point.y - press.location.y) <= Self.holdSlop else {
            self.press = nil // a selection rectangle, for example
            return nil
        }
        guard held == [.shift], environment.now - press.time >= Self.holdDuration, environment.isFinderActive else { return nil }
        return ringKeys().mode(for: .shift)
    }

    /// The wheel switched rings some other way (scrolling).
    func modeChanged(to mode: RingMode) {
        if case .showingMenu = state { state = .showingMenu(mode) }
    }

    private func mode(for tapped: Set<ModifierKey>) -> RingMode? {
        let keys = ringKeys()
        // Deterministic if two keys land in the same poll.
        return ModifierKey.allCases.filter(tapped.contains).lazy.compactMap(keys.mode(for:)).first
    }

    /// Which modifier keys the watcher saw and whether polling stalled, to
    /// explain a wheel that doesn't open. Only modifier keys, never typing.
    private func logPoll(held: Set<ModifierKey>) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPoll > 0.1 { log.notice("poll gap: \(Int((now - self.lastPoll) * 1000), privacy: .public) ms") }
        lastPoll = now
        if held != heldKeys {
            log.notice("keys: \(held.map(\.rawValue).sorted().joined(separator: "+"), privacy: .public)")
        }
    }

    private func startPolling() {
        heldKeys = environment.pressedKeys
        lastPoll = ProcessInfo.processInfo.systemUptime
        if !heldKeys.isEmpty {
            log.notice("keys held at mouse down: \(self.heldKeys.map(\.rawValue).sorted().joined(separator: "+"), privacy: .public)")
        }
        guard usesTimer, timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // .common so it keeps firing during event tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
}

/// The real system state.
@MainActor
final class SystemDragEnvironment: DragEnvironment {
    private let pasteboard = NSPasteboard(name: .drag)

    var isMouseButtonDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }
    var dragChangeCount: Int { pasteboard.changeCount }
    var dragHasFileURLs: Bool { pasteboard.types?.contains(.fileURL) ?? false }
    var pressedKeys: Set<ModifierKey> { ModifierKey.pressed(in: NSEvent.modifierFlags) }
    var mouseLocation: CGPoint { NSEvent.mouseLocation }
    var isFinderActive: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

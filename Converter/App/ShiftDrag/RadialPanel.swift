import AppKit
import Carbon.HIToolbox
import ConverterCore
import os
import SwiftUI

/// The floating window that holds the wheel. Borderless and non-activating,
/// so the app the drag started in (Finder) keeps focus and the drag carries
/// on uninterrupted.
@MainActor
final class RadialPanel: NSPanel {
    /// How the wheel is operated.
    enum InputMode {
        /// Files are dragged onto it. Never takes the keyboard.
        case drag
        /// Opened for files already chosen: point, click and keys.
        case click
    }

    let model: RadialMenuModel
    private(set) var inputMode: InputMode = .drag
    /// The wheel is on its way out; clicks and keys no longer count.
    private var isClosing = false
    private var outsideClickMonitor: Any?
    /// Called with what was chosen and the dropped files.
    var onPick: ((RadialMenuModel.Target, [InputFile]) -> Void)?
    /// The ring changed by scrolling (so the drag watcher can follow).
    var onModeChange: ((RingMode) -> Void)?
    /// The wheel is about to appear.
    var onShow: (() -> Void)?
    /// Screen point at the ring's centre while visible.
    private(set) var ringCenter: CGPoint = .zero

    let dropView: RadialDropView
    private var hideTask: Task<Void, Never>?
    /// Bumped on every show, so a fade-out that finishes after the panel
    /// was shown again doesn't hide it.
    private var generation = 0
    private var scrollMonitor: Any?
    private var scroller = RingScroller()
    private let log = Logger(subsystem: AppInfo.bundleID, category: "shift-drag")

    init(model: RadialMenuModel) {
        self.model = model
        let side = model.geometry.panelSide
        let bounds = NSRect(x: 0, y: 0, width: side, height: side)
        dropView = RadialDropView(model: model, frame: bounds)
        super.init(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // the ring draws its own
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        let container = NSView(frame: bounds)
        let host = NSHostingView(rootView: RadialMenuView(model: model))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        dropView.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.addSubview(dropView) // on top, so drags reach it first
        contentView = container

        dropView.onDrop = { [weak self] target in self?.picked(target) }
        dropView.onScroll = { [weak self] event in self?.scrolled(event) }
        dropView.onChoice = { [weak self] choice in self?.chosen(choice) }
        dropView.onStepRing = { [weak self] steps in self?.stepRing(by: steps) }
    }

    override var canBecomeKey: Bool { inputMode == .click && !isClosing }
    override var canBecomeMain: Bool { false }

    /// Shows the wheel on `mode`, centred on `screenPoint`, nudged inwards
    /// near screen edges so the whole ring stays visible. Returns a number
    /// for this showing, to pass to `load`.
    @discardableResult
    func show(_ mode: RingMode, at screenPoint: CGPoint, input: InputMode = .drag) -> Int {
        onShow?()
        hideTask?.cancel()
        generation += 1
        isClosing = false
        inputMode = input
        dropView.inputMode = input
        model.reset(mode: mode)
        scroller = RingScroller()
        let g = model.geometry
        let screen = NSScreen.screens.first { NSMouseInRect(screenPoint, $0.frame, false) } ?? NSScreen.main
        var center = screenPoint
        if let visible = screen?.visibleFrame {
            let margin = g.outerRadius + 8
            center.x = min(max(center.x, visible.minX + margin), visible.maxX - margin)
            center.y = min(max(center.y, visible.minY + margin), visible.maxY - margin)
        }
        ringCenter = center
        setFrame(NSRect(x: center.x - g.panelSide / 2, y: center.y - g.panelSide / 2,
                        width: g.panelSide, height: g.panelSide), display: false)
        // The wheel springs in (or just fades, with Reduce Motion) on the
        // next frame, once the window is up.
        model.isPresented = false
        alphaValue = 1
        orderFrontRegardless()
        if input == .click {
            // Non-activating: the wheel gets the keyboard, Finder stays in front.
            makeKey()
            makeFirstResponder(dropView)
            watchForOutsideClicks()
        } else {
            stopWatchingForOutsideClicks()
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.model.isPresented = true }
        }
        // Scrolls over other windows (the wheel may not be under the
        // pointer) still switch rings. Mouse monitors need no permission.
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.scrolled(event) }
            }
        }
        log.notice("wheel shown: \(mode.rawValue, privacy: .public)")
        return generation
    }

    /// Fills the wheel opened by the `show` that returned `showing`. Ignored
    /// when it has been closed, or opened again, since.
    func load(_ urls: [URL], for showing: Int) {
        guard isOpen(showing) else { return }
        model.load(urls)
        dropView.refreshHover()
    }

    func isOpen(_ showing: Int) -> Bool {
        showing == generation && isVisible && !isClosing
    }

    // MARK: Click mode

    private func watchForOutsideClicks() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func stopWatchingForOutsideClicks() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    /// Another window took the keyboard, so the wheel is no longer in use.
    override func resignKey() {
        super.resignKey()
        if inputMode == .click, !isClosing { hide() }
    }

    private func chosen(_ choice: RadialMenuModel.Choice) {
        guard inputMode == .click, !isClosing else { return }
        switch choice {
        case .pick(let target): picked(target)
        case .cancel: hide()
        case .openedGroup: break
        }
    }

    private func stepRing(by steps: Int) {
        guard isVisible, !isClosing else { return }
        let mode = model.mode.advanced(by: steps)
        model.setMode(mode)
        onModeChange?(mode)
    }

    /// Shows another ring (a different key was tapped).
    func switchMode(_ mode: RingMode) {
        guard isVisible else { return }
        model.setMode(mode)
        log.notice("ring: \(mode.rawValue, privacy: .public)")
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        stopWatchingForOutsideClicks()
        guard isVisible, !isClosing else { return }
        isClosing = true
        let shown = generation
        model.isPresented = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000) // let the wheel animate away
            guard let self, self.generation == shown else { return }
            self.orderOut(nil)
            self.isClosing = false
            self.inputMode = .drag
            self.dropView.inputMode = .drag
            self.model.reset()
        }
        log.notice("wheel hidden")
    }

    /// The mouse button came up. A drop on the wheel arrives a moment later,
    /// so wait before hiding rather than pulling the window out from under it.
    func dragEnded() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func scrolled(_ event: NSEvent) {
        guard isVisible, let steps = scroller.steps(for: ScrollSample(event)) else { return }
        let mode = model.mode.advanced(by: steps)
        model.setMode(mode)
        onModeChange?(mode)
        log.notice("ring (scroll): \(mode.rawValue, privacy: .public)")
    }

    private func picked(_ target: RadialMenuModel.Target) {
        let inputs = model.inputs
        log.notice("dropped on \(target.title, privacy: .public) with \(inputs.count) item(s)")
        hide()
        onPick?(target, inputs)
    }
}

// MARK: - Drop target

/// Transparent layer over the wheel that receives the drag, tracks which
/// slice is under the cursor, and reports the drop.
@MainActor
final class RadialDropView: NSView {
    /// How long the cursor rests on a group ("More Formats", "Resize")
    /// before its sub-ring opens.
    static let dwellNanoseconds: UInt64 = 250_000_000

    var onDrop: ((RadialMenuModel.Target) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    /// A click or key chose something (click mode only).
    var onChoice: ((RadialMenuModel.Choice) -> Void)?
    /// An arrow key asks for another ring (click mode only).
    var onStepRing: ((Int) -> Void)?
    var inputMode: RadialPanel.InputMode = .drag
    /// The pointer in window coordinates; tests put it somewhere fixed.
    lazy var pointer: () -> NSPoint? = { [weak self] in self?.window?.mouseLocationOutsideOfEventStream }
    private var pressed = false
    private let model: RadialMenuModel
    private var dwellTask: Task<Void, Never>?

    init(model: RadialMenuModel, frame: NSRect) {
        self.model = model
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }

    // MARK: Click mode

    override var acceptsFirstResponder: Bool { inputMode == .click }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        guard inputMode == .click else { return }
        point(at: ringPoint(for: event.locationInWindow), allowDwell: true)
    }

    override func mouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard inputMode == .click else { return }
        dwellTask?.cancel()
        model.clearHover()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = inputMode == .click
    }

    override func mouseUp(with event: NSEvent) {
        guard inputMode == .click, pressed else { return }
        pressed = false
        click(at: ringPoint(for: event.locationInWindow))
    }

    /// A full click at `ringPoint` (relative to the centre, y up).
    func click(at ringPoint: CGPoint) {
        point(at: ringPoint, allowDwell: false)
        dwellTask?.cancel()
        let radius = hypot(ringPoint.x, ringPoint.y)
        if model.phase == .waiting, radius >= model.geometry.innerRadius, radius <= model.geometry.outerRadius {
            return // the files aren't known yet; don't close under an early click
        }
        onChoice?(model.choose())
    }

    override func keyDown(with event: NSEvent) {
        guard inputMode == .click else { return super.keyDown(with: event) }
        press(keyCode: event.keyCode)
    }

    func press(keyCode: UInt16) {
        dwellTask?.cancel()
        switch Int(keyCode) {
        case kVK_RightArrow: moveSelection(by: 1)
        case kVK_LeftArrow: moveSelection(by: -1)
        case kVK_UpArrow: onStepRing?(1)
        case kVK_DownArrow: onStepRing?(-1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // Nothing selected: stay open instead of cancelling.
            guard model.hit != .outside else { return }
            let choice = model.choose()
            if case .openedGroup = choice { moveSelection(by: 1) }
            onChoice?(choice)
        default:
            // Escape, or typing meant for another app: get out of the way.
            onChoice?(.cancel)
        }
    }

    private func moveSelection(by step: Int) {
        model.moveSelection(by: step)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: model.caption.title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The files arrived under a pointer that may already rest on a slice.
    func refreshHover() {
        guard inputMode == .click, let location = pointer() else { return }
        point(at: ringPoint(for: location), allowDwell: true)
        if model.hit == .center { model.clearHover() } // it opened there; don't say "Cancel" yet
    }

    private func point(at ringPoint: CGPoint, allowDwell: Bool) {
        if let group = model.hover(at: ringPoint), allowDwell { openAfterDwell(group) }
    }

    private func openAfterDwell(_ group: Int) {
        dwellTask?.cancel()
        dwellTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.dwellNanoseconds)
            guard !Task.isCancelled else { return }
            self?.model.openGroup(group)
        }
    }

    // MARK: Drag mode

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Only now does the app read the drag's contents: the user has
        // brought the files to this window.
        if model.phase == .waiting { model.load(StatusDropView.fileURLs(in: sender)) }
        return track(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        track(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dwellTask?.cancel()
        model.clearHover()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        _ = track(sender, allowDwell: false)
        dwellTask?.cancel()
        // No target (centre, a group, outside) returns false, and the source
        // slides the files back: nothing happens.
        guard let target = model.target else { return false }
        onDrop?(target)
        return true
    }

    /// Point relative to the ring centre, y up.
    func ringPoint(for windowPoint: NSPoint) -> CGPoint {
        let local = convert(windowPoint, from: nil)
        return CGPoint(x: local.x - bounds.midX, y: local.y - bounds.midY)
    }

    private func track(_ sender: NSDraggingInfo, allowDwell: Bool = true) -> NSDragOperation {
        point(at: ringPoint(for: sender.draggingLocation), allowDwell: allowDwell)
        return model.target == nil ? [] : DropOperation.safe(within: sender.draggingSourceOperationMask)
    }
}

/// The operation to accept a file drop with. Held modifier keys narrow what
/// the source allows (Command means move, generic; Control means link;
/// Option means copy), and a drop outside that mask is refused. So accept
/// whichever harmless operation is allowed, and never `.move` or `.delete`:
/// Converter only reads the originals.
enum DropOperation {
    static func safe(within mask: NSDragOperation) -> NSDragOperation {
        for operation in [NSDragOperation.copy, .generic, .link] where mask.contains(operation) {
            return operation
        }
        return []
    }
}

// MARK: - Scrolling between rings

/// One scroll event's essentials (testable without a real NSEvent).
struct ScrollSample {
    var deltaY: CGFloat
    var isPrecise: Bool
    var phase: NSEvent.Phase
    var isMomentum: Bool
    var time: TimeInterval

    init(deltaY: CGFloat, isPrecise: Bool, phase: NSEvent.Phase = [], isMomentum: Bool = false, time: TimeInterval) {
        self.deltaY = deltaY
        self.isPrecise = isPrecise
        self.phase = phase
        self.isMomentum = isMomentum
        self.time = time
    }

    init(_ event: NSEvent) {
        self.init(deltaY: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas, phase: event.phase,
                  isMomentum: !event.momentumPhase.isEmpty, time: event.timestamp)
    }
}

/// Turns scrolling into ring changes: one ring per trackpad swipe (momentum
/// ignored), or one per wheel notch with a short pause between.
struct RingScroller {
    static let trackpadDistance: CGFloat = 24
    static let wheelPause: TimeInterval = 0.2

    private var accumulated: CGFloat = 0
    private var switchedThisSwipe = false
    private var lastWheelSwitch: TimeInterval = -.infinity

    /// +1 (next ring), -1 (previous) or nil (no change yet). Scrolling up
    /// (positive delta) goes to the next ring.
    mutating func steps(for sample: ScrollSample) -> Int? {
        guard !sample.isMomentum else { return nil }
        if sample.isPrecise {
            if sample.phase.contains(.began) {
                accumulated = 0
                switchedThisSwipe = false
            }
            guard !switchedThisSwipe else { return nil }
            accumulated += sample.deltaY
            guard abs(accumulated) >= Self.trackpadDistance else { return nil }
            switchedThisSwipe = true
            return accumulated > 0 ? 1 : -1
        }
        guard sample.deltaY != 0, sample.time - lastWheelSwitch >= Self.wheelPause else { return nil }
        lastWheelSwitch = sample.time
        return sample.deltaY > 0 ? 1 : -1
    }
}

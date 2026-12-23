import AppKit
import CMultitouch
import EdgeInputCore
import IOKit

struct InputDevice: Equatable {
    let index: Int32
    let surface: EdgeSurface
}

/// Where edge gestures come from. Swappable for tests.
@MainActor
protocol EdgeInput: AnyObject {
    var onDevicesChanged: (([InputDevice]) -> Void)? { get set }
    /// A finger rested in the top left corner.
    var onOpenWheel: (() -> Void)? { get set }
    /// Slides, swipes and double taps. Needs Accessibility.
    var edgesOn: Bool { get set }
    /// The corner. Needs no permission.
    var cornerOn: Bool { get set }
    /// Returns false when MultitouchSupport can't be loaded.
    func start() -> Bool
    func stop()
    /// Ends any gesture now and gives the pointer back.
    func interrupt()
}

/// Reads touches from every multitouch device, runs one gesture engine per
/// device, and turns the resulting actions into system changes.
@MainActor
final class TouchController: EdgeInput {
    /// Touch frames arrive continuously while a finger rests on the surface.
    /// If they stop during a slide, the device is gone.
    static let stallLimit: TimeInterval = 0.5

    private let settings: EdgeSettings
    private let cursor: CursorFreezing
    private let isBlocked: () -> Bool
    private let press: (MediaKey, Bool) -> Void
    private let flags: () -> CGEventFlags
    private var engines: [Int32: EdgeGestureEngine] = [:]
    private var running = false
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var wakeObserver: Any?
    private var pendingRestart: DispatchWorkItem?
    private var lastFrame: TimeInterval = 0
    /// Only exists during a slide.
    private var watchdog: Timer?

    private(set) var devices: [InputDevice] = []
    var onDevicesChanged: (([InputDevice]) -> Void)?
    var onOpenWheel: (() -> Void)?
    var cornerOn = false
    var edgesOn = false {
        didSet {
            guard edgesOn != oldValue else { return }
            interrupt()
            updateCursorTap()
        }
    }

    /// - Parameter isBlocked: true while a mouse button is down or the wheel is open.
    init(settings: EdgeSettings, cursor: CursorFreezing = CursorFreeze(), isBlocked: @escaping () -> Bool,
         press: @escaping (MediaKey, Bool) -> Void = { SystemControls.press($0, fine: $1) },
         flags: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) }) {
        self.settings = settings
        self.cursor = cursor
        self.isBlocked = isBlocked
        self.press = press
        self.flags = flags
    }

    func start() -> Bool {
        guard !running else { return true }
        guard LMTLoad() else { return false }
        running = true
        updateCursorTap()
        restart()
        watchDevices()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRestart() }
        }
        return true
    }

    func stop() {
        interrupt()
        cursor.uninstall()
        guard running else { return }
        running = false
        pendingRestart?.cancel()
        LMTStop()
        iterators.forEach { IOObjectRelease($0) }
        iterators = []
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        use([])
    }

    /// Holding the cursor needs Accessibility, so only the edges use it.
    private func updateCursorTap() {
        if running && edgesOn { cursor.install() } else { cursor.uninstall() }
    }

    func interrupt() {
        for engine in engines.values { perform(engine.interrupt(), device: -1) }
        // Whatever the engines thought, the pointer comes back.
        slideOver()
    }

    // MARK: Devices

    /// Starts fresh engines for these devices.
    func use(_ devices: [InputDevice]) {
        self.devices = devices
        engines = Dictionary(uniqueKeysWithValues: devices.map { ($0.index, EdgeGestureEngine()) })
        onDevicesChanged?(devices)
    }

    private func restart() {
        guard running else { return }
        interrupt()
        // `self` outlives the callbacks: the app keeps it until it quits, and
        // `stop()` unregisters them.
        let count = LMTStart(frameHandler, Unmanaged.passUnretained(self).toOpaque())
        use((0..<count).map { index in
            let family = LMTDeviceFamily(index)
            return InputDevice(index: index, surface: family == 112 || family == 113 ? .magicMouse : .trackpad)
        })
    }

    /// Restarts shortly after a change, so a burst of IOKit notifications causes one restart.
    fileprivate func scheduleRestart() {
        interrupt()
        pendingRestart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.restart() }
        }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    /// Restarts input when a trackpad or Magic Mouse connects or disconnects.
    private func watchDevices() {
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                port, type, IOServiceMatching("AppleMultitouchDevice"), deviceChangedCallback, refcon, &iterator
            )
            guard result == KERN_SUCCESS else { continue }
            // Draining the iterator arms the notification. The existing devices are already running.
            drain(iterator)
            iterators.append(iterator)
        }
    }

    // MARK: Frames and actions

    func handle(device index: Int32, touches: [EdgeTouch], time: Double) {
        guard edgesOn || cornerOn,
              let device = devices.first(where: { $0.index == index }),
              let engine = engines[index] else { return }
        if device.surface == .magicMouse && !(edgesOn && settings.magicMouse) { return }

        lastFrame = ProcessInfo.processInfo.systemUptime
        var config = settings.engineConfig(for: device.surface)
        config.edges = edgesOn
        config.cornerHold = cornerOn
        engine.config = config
        let flags = flags()
        let gateOpen = !settings.requireModifier || flags.contains(.maskSecondaryFn) || flags.contains(.maskAlternate)
        let fineHeld = settings.fineControl && flags.contains(.maskShift) && flags.contains(.maskAlternate)
        perform(engine.process(touches: touches, time: time, gateOpen: gateOpen, fineHeld: fineHeld, blocked: isBlocked()),
                device: index)
    }

    /// Ends the slide if no frame has arrived for a while.
    func checkForStall(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if now - lastFrame > Self.stallLimit { interrupt() }
    }

    private func perform(_ actions: [EdgeAction], device: Int32) {
        for action in actions {
            switch action {
            case .slideBegan:
                if settings.freezeCursor { cursor.begin() }
                startWatchdog()
            case let .step(control, count, fine):
                let key: MediaKey
                switch control {
                case .volume: key = count > 0 ? .soundUp : .soundDown
                case .brightness: key = count > 0 ? .brightnessUp : .brightnessDown
                }
                for _ in 0..<abs(count) { press(key, fine) }
                tick(device)
            case .slideEnded:
                slideOver()
            case .toggleMute: tap(.mute, device)
            case .playPause: tap(.play, device)
            case .nextTrack: tap(.next, device)
            case .previousTrack: tap(.previous, device)
            case .openWheel:
                tick(device)
                onOpenWheel?()
            }
        }
    }

    private func slideOver() {
        cursor.end()
        watchdog?.invalidate()
        watchdog = nil
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: Self.stallLimit, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForStall() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func tap(_ key: MediaKey, _ device: Int32) {
        press(key, false)
        tick(device)
    }

    private func tick(_ device: Int32) {
        guard running, let actuationID = settings.haptics.actuationID else { return }
        if !LMTActuate(device, actuationID) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }
}

/// MultitouchSupport state codes 4 and 5 mean the finger is touching the surface.
private let touchingStates: Set<Int32> = [4, 5]

/// Runs on a MultitouchSupport thread: copies the points and hands them to the main actor.
let frameHandler: LMTFrameHandler = { index, touches, count, timestamp, context in
    guard let context else { return }
    var points: [EdgeTouch] = []
    if let touches {
        for i in 0..<Int(count) where touchingStates.contains(touches[i].state) {
            let touch = touches[i]
            points.append(EdgeTouch(id: Int(touch.identifier),
                                    x: Double(touch.normalized.position.x),
                                    y: Double(touch.normalized.position.y)))
        }
    }
    let controller = Unmanaged<TouchController>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async { [points] in
        MainActor.assumeIsolated { controller.handle(device: index, touches: points, time: timestamp) }
    }
}

/// Runs on the main queue, which the notification port was given.
private func deviceChangedCallback(refcon: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    drain(iterator)
    guard let refcon else { return }
    let controller = Unmanaged<TouchController>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated { controller.scheduleRestart() }
}

private func drain(_ iterator: io_iterator_t) {
    while case let service = IOIteratorNext(iterator), service != 0 {
        IOObjectRelease(service)
    }
}

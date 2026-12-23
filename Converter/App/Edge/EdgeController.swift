import AppKit
import Combine
import os

/// Owns the trackpad input. Switches the edges and the corner on and off, and
/// knows why they aren't working. Reads no touches unless one of them is on
/// and allowed.
@MainActor
final class EdgeController: ObservableObject {
    enum Status: Equatable {
        case off
        case needsAccessibility
        /// MultitouchSupport couldn't be loaded.
        case unavailable
        case running
    }

    enum CornerStatus: Equatable {
        case off, unavailable, running
    }

    let settings: EdgeSettings
    let cornerSettings: CornerWheelSettings
    @Published private(set) var cornerStatus: CornerStatus = .off
    /// A finger rested in the trackpad's top left corner.
    var onOpenWheel: (() -> Void)?
    @Published private(set) var status: Status = .off
    @Published private(set) var devices: [InputDevice] = []

    private let input: EdgeInput
    private let permission: AccessibilityPermission
    private var active = false
    private var subscriptions: Set<AnyCancellable> = []
    private let log = Logger(subsystem: AppInfo.bundleID, category: "edges")

    init(settings: EdgeSettings, cornerSettings: CornerWheelSettings, input: EdgeInput, permission: AccessibilityPermission) {
        self.settings = settings
        self.cornerSettings = cornerSettings
        self.input = input
        self.permission = permission
        input.onDevicesChanged = { [weak self] in self?.devices = $0 }
        input.onOpenWheel = { [weak self] in self?.onOpenWheel?() }
        permission.onChange = { [weak self] in self?.refresh() }
    }

    /// Call once at launch. Never prompts.
    func activate() {
        active = true
        refresh()
        // Give the pointer back before the Mac sleeps or switches user.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: name)
                .sink { [weak self] _ in self?.interrupt() }
                .store(in: &subscriptions)
        }
    }

    var isEnabled: Bool { settings.enabled }

    /// Turning the edges on may ask for Accessibility, once ever.
    func setEnabled(_ on: Bool) {
        objectWillChange.send()
        settings.enabled = on
        if on, !permission.isGranted, !settings.askedForAccessibility {
            settings.askedForAccessibility = true
            permission.ask()
        }
        refresh()
    }

    /// The corner needs no permission of its own to be noticed.
    func setCornerEnabled(_ on: Bool) {
        objectWillChange.send()
        cornerSettings.enabled = on
        refresh()
    }

    /// Brings the input in line with the switches and the permission.
    func refresh() {
        let wantsEdges = active && settings.enabled
        let wantsCorner = active && cornerSettings.enabled
        let edgesAllowed = wantsEdges && permission.isGranted
        input.edgesOn = edgesAllowed
        input.cornerOn = wantsCorner
        var works = true
        if edgesAllowed || wantsCorner { works = input.start() } else { input.stop() }

        let corner: CornerStatus = !wantsCorner ? .off : works ? .running : .unavailable
        if corner != cornerStatus {
            cornerStatus = corner
            log.notice("corner: \(String(describing: corner), privacy: .public)")
        }
        let new: Status = !wantsEdges ? .off : !edgesAllowed ? .needsAccessibility : works ? .running : .unavailable
        guard new != status else { return }
        status = new
        log.notice("edges: \(String(describing: new), privacy: .public)")
    }

    /// Ends a gesture in progress, for example because the wheel opens.
    func interrupt() {
        input.interrupt()
    }

    func shutDown() {
        active = false
        refresh()
        input.stop()
    }

    func openAccessibilitySettings() {
        permission.openSystemSettings()
    }
}

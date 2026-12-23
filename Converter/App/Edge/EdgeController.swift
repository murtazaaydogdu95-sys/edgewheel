import AppKit
import Combine
import os

/// Switches the trackpad edges on and off, and knows why they aren't working.
/// Reads no touches unless they are on and allowed.
@MainActor
final class EdgeController: ObservableObject {
    enum Status: Equatable {
        case off
        case needsAccessibility
        /// MultitouchSupport couldn't be loaded.
        case unavailable
        case running
    }

    let settings: EdgeSettings
    @Published private(set) var status: Status = .off
    @Published private(set) var devices: [InputDevice] = []

    private let input: EdgeInput
    private let permission: AccessibilityPermission
    private var active = false
    private var subscriptions: Set<AnyCancellable> = []
    private let log = Logger(subsystem: AppInfo.bundleID, category: "edges")

    init(settings: EdgeSettings, input: EdgeInput, permission: AccessibilityPermission) {
        self.settings = settings
        self.input = input
        self.permission = permission
        input.onDevicesChanged = { [weak self] in self?.devices = $0 }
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

    /// Brings the input in line with the switch and the permission.
    func refresh() {
        let new: Status
        if !active || !settings.enabled {
            new = .off
        } else if !permission.isGranted {
            new = .needsAccessibility
        } else {
            new = status == .running || input.start() ? .running : .unavailable
        }
        if new != .running { input.stop() }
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

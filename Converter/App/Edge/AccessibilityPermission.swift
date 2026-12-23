import AppKit
import ApplicationServices

/// The Accessibility permission. Swappable for tests.
@MainActor
protocol AccessibilityPermission: AnyObject {
    var isGranted: Bool { get }
    /// Called when it may have changed.
    var onChange: (() -> Void)? { get set }
    /// Shows macOS's own prompt.
    func ask()
    func openSystemSettings()
}

@MainActor
final class SystemAccessibilityPermission: AccessibilityPermission {
    var onChange: (() -> Void)?

    init() {
        // macOS posts this when any app's Accessibility access changes. The
        // new state is readable a moment later.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { self?.onChange?() }
            }
        }
    }

    var isGranted: Bool { AXIsProcessTrusted() }

    func ask() {
        // The literal value of kAXTrustedCheckOptionPrompt, a global that
        // Swift 6 considers unsafe to read.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}

import AppKit

/// Media keys as defined by IOKit's `NX_KEYTYPE_*` constants.
enum MediaKey: Int {
    case soundUp = 0
    case soundDown = 1
    case brightnessUp = 2
    case brightnessDown = 3
    case mute = 7
    case play = 16
    case next = 17
    case previous = 18
}

/// Changes system state by posting the same events the hardware media keys
/// send. macOS then applies the change and shows its own on-screen display.
/// Needs Accessibility.
enum SystemControls {
    /// Presses and releases a media key. With `fine`, Shift-Option is held,
    /// which makes macOS move volume and brightness by a quarter step.
    static func press(_ key: MediaKey, fine: Bool = false) {
        post(key, down: true, fine: fine)
        post(key, down: false, fine: fine)
    }

    private static func post(_ key: MediaKey, down: Bool, fine: Bool) {
        var flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
        if fine { flags.formUnion([.shift, .option]) }
        let data1 = (key.rawValue << 16) | ((down ? 0xa : 0xb) << 8)
        let event = NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1
        )
        event?.cgEvent?.post(tap: .cghidEventTap)
    }
}

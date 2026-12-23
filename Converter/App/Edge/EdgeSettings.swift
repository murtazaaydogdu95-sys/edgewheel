import EdgeInputCore
import Foundation

enum HapticStrength: Int, CaseIterable, Identifiable {
    case off, light, medium, strong

    var id: Int { rawValue }
    var title: String { String(describing: self).capitalized }

    /// MultitouchSupport actuation waveform for this strength.
    var actuationID: Int32? {
        switch self {
        case .off: return nil
        case .light: return 3
        case .medium: return 4
        case .strong: return 6
        }
    }
}

/// Settings for the trackpad edges, saved in UserDefaults under `edge.`.
@MainActor
final class EdgeSettings: ObservableObject {
    static let prefix = "edge."

    private let defaults: UserDefaults

    /// Off until the user turns it on, because it needs Accessibility.
    @Published var enabled: Bool { didSet { save(enabled, "enabled") } }
    @Published var edgeWidth: Double { didSet { save(edgeWidth, "edgeWidth") } }
    @Published var sensitivity: Double { didSet { save(sensitivity, "sensitivity") } }
    @Published var haptics: HapticStrength { didSet { save(haptics.rawValue, "haptics") } }
    @Published var swapSides: Bool { didSet { save(swapSides, "swapSides") } }
    @Published var bottomQuarterOnly: Bool { didSet { save(bottomQuarterOnly, "bottomQuarterOnly") } }
    @Published var requireModifier: Bool { didSet { save(requireModifier, "requireModifier") } }
    @Published var freezeCursor: Bool { didSet { save(freezeCursor, "freezeCursor") } }
    @Published var fineControl: Bool { didSet { save(fineControl, "fineControl") } }
    @Published var preciseSliding: Bool { didSet { save(preciseSliding, "preciseSliding") } }
    @Published var mediaStrip: Bool { didSet { save(mediaStrip, "mediaStrip") } }
    @Published var reverseSwipe: Bool { didSet { save(reverseSwipe, "reverseSwipe") } }
    @Published var doubleTapPlayPause: Bool { didSet { save(doubleTapPlayPause, "doubleTapPlayPause") } }
    @Published var quickMute: Bool { didSet { save(quickMute, "quickMute") } }
    @Published var magicMouse: Bool { didSet { save(magicMouse, "magicMouse") } }
    /// macOS has shown its Accessibility prompt once; don't ask again.
    var askedForAccessibility: Bool { didSet { save(askedForAccessibility, "askedForAccessibility") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool = false) -> Bool {
            defaults.object(forKey: Self.prefix + key) as? Bool ?? fallback
        }
        func number(_ key: String, _ fallback: Double, in range: ClosedRange<Double>) -> Double {
            let value = defaults.object(forKey: Self.prefix + key) as? Double ?? fallback
            return min(max(value, range.lowerBound), range.upperBound)
        }
        enabled = bool("enabled")
        edgeWidth = number("edgeWidth", 0.08, in: Self.edgeWidths)
        sensitivity = number("sensitivity", 1, in: Self.sensitivities)
        haptics = (defaults.object(forKey: Self.prefix + "haptics") as? Int).flatMap(HapticStrength.init(rawValue:)) ?? .light
        swapSides = bool("swapSides")
        bottomQuarterOnly = bool("bottomQuarterOnly")
        requireModifier = bool("requireModifier")
        freezeCursor = bool("freezeCursor", true)
        fineControl = bool("fineControl", true)
        preciseSliding = bool("preciseSliding")
        mediaStrip = bool("mediaStrip", true)
        reverseSwipe = bool("reverseSwipe")
        doubleTapPlayPause = bool("doubleTapPlayPause", true)
        quickMute = bool("quickMute", true)
        magicMouse = bool("magicMouse")
        askedForAccessibility = bool("askedForAccessibility")
    }

    static let edgeWidths = 0.04...0.16
    static let sensitivities = 0.5...2.0

    func engineConfig(for surface: EdgeSurface) -> EdgeConfig {
        var config = EdgeConfig()
        config.edgeWidth = edgeWidth
        config.sensitivity = sensitivity
        config.swapSides = swapSides
        config.bottomQuarterOnly = bottomQuarterOnly
        config.preciseSliding = preciseSliding
        config.mediaStrip = mediaStrip
        config.reverseSwipe = reverseSwipe
        config.doubleTapPlayPause = doubleTapPlayPause
        config.quickMute = quickMute
        config.surface = surface
        return config
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: Self.prefix + key)
    }
}

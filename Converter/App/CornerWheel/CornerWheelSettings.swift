import Foundation

/// Settings for the corner wheel, saved in UserDefaults under `cornerWheel.`.
@MainActor
final class CornerWheelSettings: ObservableObject {
    static let prefix = "cornerWheel."

    private let defaults: UserDefaults

    /// Off until the user turns it on, because it reads Finder's selection.
    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.prefix + "enabled") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.prefix + "enabled")
    }
}

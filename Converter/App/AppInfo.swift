import Foundation

/// The app's name and bundle ID, read from the built bundle. Both are set
/// once, in `Converter/project.yml` (`APP_NAME` and `APP_BUNDLE_ID`).
enum AppInfo {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName
    static let bundleID = Bundle.main.bundleIdentifier ?? name
    /// The licenses of the projects this app contains code from.
    static let noticesURL = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
}

import SwiftUI

/// The Corner Wheel tab of the settings window.
struct CornerWheelSettingsView: View {
    @ObservedObject var corner: CornerWheelController
    @ObservedObject var edges: EdgeController

    init(corner: CornerWheelController) {
        self.corner = corner
        edges = corner.edges
    }

    var body: some View {
        Form {
            Section {
                Toggle("Open the wheel from the trackpad corner", isOn: Binding(
                    get: { corner.isEnabled }, set: { corner.setEnabled($0) }))
                if edges.cornerStatus == .unavailable {
                    caption("This version of macOS doesn't give access to the trackpad's touches. Everything else keeps working.")
                }
            } footer: {
                caption("Select files in Finder or on the desktop, then rest one finger in the top left corner of the trackpad for a moment. Click a slice, or use the arrow keys and Return. Click the middle or press Escape to cancel.")
            }
            if corner.isEnabled {
                Section("Access to Finder") {
                    HStack {
                        caption(status)
                        Spacer()
                        if corner.automation != .allowed {
                            Button("Open Automation…") { corner.openAutomationSettings() }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { corner.refreshStatus() }
    }

    private var status: String {
        switch corner.automation {
        case .allowed: return "Allowed. Used only to read which files you selected."
        case .denied: return "Not allowed. Turn on Finder under \(AppInfo.name) in Automation."
        case .notAskedYet: return "macOS will ask the first time you use the corner."
        case .unknown: return "Unknown. If the corner doesn't work, check Finder under \(AppInfo.name) in Automation."
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }
}

import EdgeInputCore
import SwiftUI

/// The Edges tab of the settings window.
struct EdgeSettingsView: View {
    @ObservedObject var edges: EdgeController
    @ObservedObject var settings: EdgeSettings

    init(edges: EdgeController) {
        self.edges = edges
        settings = edges.settings
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use the trackpad edges", isOn: Binding(get: { edges.isEnabled }, set: { edges.setEnabled($0) }))
                status
            } footer: {
                caption("Slide one finger along the \(settings.swapSides ? "left" : "right") edge for volume and the \(settings.swapSides ? "right" : "left") edge for brightness. Edges pause while a mouse button is down or the wheel is open.")
            }
            Group {
                Section("Slides") {
                    slider("Sensitivity", $settings.sensitivity, in: EdgeSettings.sensitivities,
                           label: String(format: "%.1f×", settings.sensitivity))
                    slider("Edge width", $settings.edgeWidth, in: EdgeSettings.edgeWidths,
                           label: "\(Int((settings.edgeWidth * 100).rounded())) %")
                    Picker("Haptic feedback", selection: $settings.haptics) {
                        ForEach(HapticStrength.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Swap volume and brightness", isOn: $settings.swapSides)
                    Toggle("Start only in the bottom quarter", isOn: $settings.bottomQuarterOnly)
                    Toggle("Always use fine steps", isOn: $settings.preciseSliding)
                    Toggle("Fine steps while holding ⇧⌥", isOn: $settings.fineControl)
                    Toggle("Only while holding Fn or ⌥", isOn: $settings.requireModifier)
                    Toggle("Keep the pointer still while sliding", isOn: $settings.freezeCursor)
                }
                Section("Taps and media") {
                    Toggle("Double-tap the top right corner to mute", isOn: $settings.quickMute)
                    Toggle("Swipe the bottom edge to change track", isOn: $settings.mediaStrip)
                    Toggle("Double-tap the bottom edge to play or pause", isOn: $settings.doubleTapPlayPause)
                        .disabled(!settings.mediaStrip)
                    Toggle("Reverse the swipe direction", isOn: $settings.reverseSwipe)
                        .disabled(!settings.mediaStrip)
                }
                Section {
                    Toggle("Also use the edges of a Magic Mouse", isOn: $settings.magicMouse)
                }
            }
            .disabled(!edges.isEnabled)
        }
        .formStyle(.grouped)
        .onAppear { edges.refresh() }
    }

    @ViewBuilder private var status: some View {
        switch edges.status {
        case .off:
            EmptyView()
        case .running:
            let trackpad = edges.devices.contains { $0.surface == .trackpad }
            caption(trackpad ? "On and working with your trackpad." : "On, but no trackpad is connected.")
        case .needsAccessibility:
            HStack {
                caption("macOS must allow this first: turn on \(AppInfo.name) under Accessibility. It is used to change volume and brightness and to hold the pointer still.")
                Spacer()
                Button("Open Accessibility…") { edges.openAccessibilitySettings() }
            }
        case .unavailable:
            caption("This version of macOS doesn't give access to the trackpad's touches. Everything else keeps working.")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func slider(_ title: String, _ value: Binding<Double>, in range: ClosedRange<Double>, label: String) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range).frame(width: 180).accessibilityLabel(title)
                Text(label).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }
}

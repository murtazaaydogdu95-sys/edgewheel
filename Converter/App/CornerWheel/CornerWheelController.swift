import AppKit
import os

/// Corner of the trackpad → the wheel, for the files selected in Finder.
@MainActor
final class CornerWheelController: ObservableObject {
    @Published private(set) var automation: AutomationStatus = .unknown

    let edges: EdgeController
    private let panel: RadialPanel
    private let finder: FinderSelecting
    private let pointer: () -> CGPoint
    private let showMessage: (String) -> Void
    private(set) var work: Task<Void, Never>?
    private let log = Logger(subsystem: AppInfo.bundleID, category: "corner-wheel")

    init(edges: EdgeController, panel: RadialPanel, finder: FinderSelecting,
         pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation }, showMessage: @escaping (String) -> Void) {
        self.edges = edges
        self.panel = panel
        self.finder = finder
        self.pointer = pointer
        self.showMessage = showMessage
        edges.onOpenWheel = { [weak self] in self?.open() }
    }

    var isEnabled: Bool { edges.cornerSettings.enabled }

    /// Turning it on lets macOS ask for access to Finder. macOS asks only once.
    func setEnabled(_ on: Bool) {
        objectWillChange.send()
        edges.setCornerEnabled(on)
        guard on else { return }
        work = Task { automation = await finder.requestPermission() }
    }

    func refreshStatus() {
        Task { automation = await finder.status() }
    }

    func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens the wheel at the pointer at once; the files follow when Finder answers.
    func open() {
        guard !panel.isVisible else { return }
        guard finder.isFinderActive else {
            showMessage("Select files in Finder first, then rest a finger in the corner.")
            return
        }
        let showing = panel.show(.formats, at: pointer(), input: .click)
        work = Task { await fill(showing) }
    }

    private func fill(_ showing: Int) async {
        do {
            let status = await finder.status()
            automation = status
            if status == .notAskedYet {
                // macOS is about to ask; the wheel would be in the way.
                close(showing)
                automation = await finder.requestPermission()
                if automation == .allowed { showMessage("Ready. Rest a finger in the corner again.") }
                return
            }
            guard status != .denied else { throw FinderSelectionError.notAllowed }
            let files = try await finder.selection()
            log.notice("Finder selection: \(files.count, privacy: .public) item(s)")
            guard !files.isEmpty else { return fail(showing, "Nothing is selected in Finder.") }
            panel.load(files, for: showing)
        } catch FinderSelectionError.notAllowed {
            automation = .denied
            fail(showing, "\(AppInfo.name) isn't allowed to see what you selected in Finder. Turn it on in Settings › Corner Wheel.")
        } catch FinderSelectionError.timedOut {
            fail(showing, "Finder didn't answer in time. Try again.")
        } catch {
            log.error("Finder selection failed: \(String(describing: error), privacy: .public)")
            fail(showing, "Couldn't read the selection in Finder.")
        }
    }

    private func close(_ showing: Int) {
        if panel.isOpen(showing) { panel.hide() }
    }

    /// Explains why, unless the user has already closed the wheel.
    private func fail(_ showing: Int, _ message: String) {
        guard panel.isOpen(showing) else { return }
        panel.hide()
        showMessage(message)
    }
}

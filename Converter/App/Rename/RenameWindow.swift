import AppKit
import SwiftUI

/// Opens the rename window for a set of files.
@MainActor
final class RenameWindowController: NSObject, NSWindowDelegate {
    private let history: UndoHistory
    private var window: NSWindow?
    private(set) var model: RenameModel?
    /// False in tests, so no window appears.
    var showsWindow = true

    init(history: UndoHistory) {
        self.history = history
    }

    func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let model = RenameModel(urls: urls)
        model.onRenamed = { [history] moves in history.recordRename(moves) }
        model.onFinish = { [weak self] in self?.finish() }
        self.model = model
        Task { await model.loadDates() }
        guard showsWindow else { return }

        let window = self.window ?? makeWindow()
        self.window = window
        window.contentView = NSHostingView(rootView: RenameView(model: model))
        window.title = model.urls.count == 1 ? "Rename “\(model.urls[0].lastPathComponent)”" : "Rename \(model.urls.count) Items"
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        model = nil
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 560, height: 340)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("RenameWindow")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        model = nil
    }
}

struct RenameView: View {
    @ObservedObject var model: RenameModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("How to rename", selection: $model.rule.kind) {
                ForEach(RenameRule.Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            options.frame(minHeight: 28)
            preview
            HStack {
                Text(status).font(.callout).foregroundStyle(isProblem ? Color.red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel", role: .cancel) { model.cancel() }.keyboardShortcut(.cancelAction)
                Button("Rename") { model.rename() }.keyboardShortcut(.defaultAction).disabled(!model.canRename)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var options: some View {
        switch model.rule.kind {
        case .number:
            HStack(spacing: 12) {
                TextField("Name", text: $model.rule.name, prompt: Text("Keep each file's own name"))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New name")
                Text("Start at").fixedSize()
                TextField("Start at", value: Binding(get: { model.rule.start }, set: { model.rule.start = min(max($0, 0), 999_999) }),
                          format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 60)
                placePicker("Number")
            }
        case .date:
            HStack(spacing: 12) {
                Text("The day a photo was taken, or else the day the file was created.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                placePicker("Date")
            }
        case .replace:
            HStack(spacing: 12) {
                TextField("Find", text: $model.rule.find).textFieldStyle(.roundedBorder)
                TextField("Replace with", text: $model.rule.replacement).textFieldStyle(.roundedBorder)
                Toggle("Match case", isOn: $model.rule.matchCase).fixedSize()
            }
        }
    }

    private func placePicker(_ part: String) -> some View {
        Picker(part, selection: $model.rule.before) {
            Text("After name").tag(false)
            Text("Before name").tag(true)
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel("\(part) position")
    }

    private var preview: some View {
        List(model.rows) { row in
            HStack(spacing: 8) {
                Text(row.url.lastPathComponent)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right").foregroundStyle(.tertiary).accessibilityLabel("becomes")
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.newName).foregroundStyle(row.isChanged ? .primary : .secondary)
                    if let problem = row.problem { Text(problem).font(.caption).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityElement(children: .combine)
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
    }

    private var isProblem: Bool { model.error != nil || model.problemCount > 0 }

    private var status: String {
        if let error = model.error { return error }
        if model.problemCount > 0 {
            return model.problemCount == 1 ? "1 name can't be used." : "\(model.problemCount) names can't be used."
        }
        let count = model.changes.count
        return count == 0 ? "No names change yet." : count == 1 ? "1 name will change." : "\(count) names will change."
    }
}

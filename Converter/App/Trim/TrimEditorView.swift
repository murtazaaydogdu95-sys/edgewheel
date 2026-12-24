import AppKit
import AVKit
import Combine
import ConverterCore
import SwiftUI

/// Opens the trim window. Each trimmed copy is saved beside its original
/// like any other conversion, through the job queue.
@MainActor
final class TrimEditorController: NSObject, NSWindowDelegate {
    private let queue: JobQueue
    private var window: NSWindow?
    private(set) var model: TrimEditorModel?
    private var title: AnyCancellable?
    /// False in tests, so no window appears and nothing plays.
    var showsWindow = true

    init(queue: JobQueue) {
        self.queue = queue
    }

    func open(_ inputs: [InputFile]) {
        guard !inputs.isEmpty else { return }
        model?.stop()
        let model = TrimEditorModel(inputs: inputs, plays: showsWindow)
        model.onTrim = { [weak self] converter, input in self?.queue.enqueue(converter, on: [input]) }
        model.onFinish = { [weak self] in self?.finish() }
        self.model = model
        guard showsWindow else { return }

        let window = self.window ?? makeWindow()
        self.window = window
        window.contentView = NSHostingView(rootView: TrimEditorView(model: model))
        title = model.$index.sink { [weak window] index in
            window?.title = "Trim “\(inputs[index].url.lastPathComponent)”"
            window?.subtitle = inputs.count > 1 ? "\(index + 1) of \(inputs.count)" : ""
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        close()
        window?.close()
    }

    private func close() {
        model?.stop()
        model = nil
        title = nil
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 680, height: 320)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("TrimEditor")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        close()
    }
}

struct TrimEditorView: View {
    @ObservedObject var model: TrimEditorModel

    var body: some View {
        VStack(spacing: 0) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.11))
            Divider()
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button { model.togglePlaying() } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .accessibilityLabel(model.isPlaying ? "Pause" : "Play the part to keep")
                    TrimBar(model: model).frame(height: 36)
                }
                controls
            }
            .disabled(model.duration <= 0 && !model.isUnreadable)
            .padding(16)
        }
    }

    @ViewBuilder private var picture: some View {
        if model.isUnreadable {
            Text("This file can't be read.").foregroundStyle(.white)
        } else if model.isSound {
            Image(systemName: "waveform").font(.system(size: 72)).foregroundStyle(.white.opacity(0.6)).accessibilityHidden(true)
        } else if let player = model.player {
            PlayerView(player: player)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            TimeField(title: "Start", seconds: model.start, set: model.setStart)
            TimeField(title: "End", seconds: model.end, set: model.setEnd)
            Text("Keeps \(TimeText.string(model.end - model.start))").foregroundStyle(.secondary).monospacedDigit().fixedSize()
            Spacer(minLength: 8)
            Button("Reset") { model.reset() }.disabled(model.isUnchanged)
            if model.inputs.count > 1 {
                Button("Skip") { model.skip() }.help("Leave this file as it is and show the next one")
            }
            Button("Cancel", role: .cancel) { model.cancel() }.keyboardShortcut(.cancelAction)
            Button(model.hasMore ? "Trim & Next" : "Trim") { model.trim() }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canTrim)
        }
    }
}

/// A time that can be typed, or nudged by a tenth of a second.
private struct TimeField: View {
    let title: String
    let seconds: Double
    let set: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            TextField(title, text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 76)
                .focused($focused)
                .onSubmit(commit)
            Stepper(title, onIncrement: { set(seconds + 0.1) }, onDecrement: { set(seconds - 0.1) }).labelsHidden()
        }
        .fixedSize()
        .onAppear { text = TimeText.string(seconds) }
        .onChange(of: seconds) { text = TimeText.string($0) }
        .onChange(of: focused) { if !$0 { commit() } }
    }

    private func commit() {
        // Untouched text is rounded to a tenth; don't move the time to it.
        if text != TimeText.string(seconds), let typed = TimeText.seconds(text) { set(typed) }
        text = TimeText.string(seconds)
    }
}

/// The whole length as a bar, with a handle at each end of the part to keep.
private struct TrimBar: View {
    @ObservedObject var model: TrimEditorModel
    private let handle: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width - 2 * handle, 1), height = geometry.size.height
            let from = x(model.start, width), to = x(model.end, width)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.1))
                    .frame(width: width, height: height).offset(x: handle)
                Rectangle().fill(Color.accentColor.opacity(0.3))
                    .frame(width: max(to - from, 0), height: height).offset(x: handle + from)
                Rectangle().fill(Color.primary)
                    .frame(width: 2, height: height).offset(x: handle + x(model.playhead, width) - 1)
                grip("Start", "chevron.compact.left", height, seconds: model.start, width: width, set: model.setStart).offset(x: from)
                grip("End", "chevron.compact.right", height, seconds: model.end, width: width, set: model.setEnd).offset(x: handle + to)
            }
            .coordinateSpace(name: "bar")
        }
    }

    private func x(_ seconds: Double, _ width: CGFloat) -> CGFloat {
        model.duration > 0 ? width * CGFloat(seconds / model.duration) : 0
    }

    private func grip(_ name: String, _ symbol: String, _ height: CGFloat, seconds: Double, width: CGFloat,
                      set: @escaping (Double) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Color.accentColor)
            .overlay { Image(systemName: symbol).foregroundStyle(.white) }
            .frame(width: handle, height: height)
            .contentShape(Rectangle().inset(by: -4))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("bar")).onChanged { value in
                // From where the handle was, so it doesn't jump to the pointer.
                let origin = dragOrigin ?? seconds
                dragOrigin = origin
                set(origin + Double(value.translation.width / width) * model.duration)
            }.onEnded { _ in dragOrigin = nil })
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(TimeText.string(seconds))
            .accessibilityAdjustableAction { set(seconds + ($0 == .increment ? 0.1 : -0.1)) }
    }

    @State private var dragOrigin: Double?
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}

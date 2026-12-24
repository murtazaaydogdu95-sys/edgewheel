import AVFoundation
import ConverterCore
import Foundation

/// Trim…: opens the trim window rather than trimming straight away.
struct TrimTool: InteractiveTool {
    let open: @MainActor @Sendable ([InputFile]) -> Void

    private var trimmer: TrimMediaConverter { TrimMediaConverter(start: 0, end: 0) }
    var id: String { trimmer.id }
    var title: String { "Trim…" }
    var role: ConverterRole { .tool }
    var isAvailable: Bool { true }

    func accepts(_ input: InputFile) -> Bool { trimmer.accepts(input) }
    func output(for input: InputFile) -> OutputSpec { trimmer.output(for: input) }

    func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        throw ConversionError.unsupported("Choose the start and end in the trim window first.")
    }

    @MainActor func begin(with inputs: [InputFile]) { open(inputs) }
}

/// The trim window's state: which file is showing, the part to keep, and
/// the player that shows it.
@MainActor
final class TrimEditorModel: ObservableObject {
    /// The shortest part that can be kept, in seconds.
    static let minimumLength = 0.1

    let inputs: [InputFile]
    /// Nil in tests, and until the first file is shown.
    let player: AVPlayer?
    @Published private(set) var index = 0
    /// Seconds; 0 while the file is being read.
    @Published private(set) var duration = 0.0
    @Published private(set) var start = 0.0
    @Published private(set) var end = 0.0
    @Published private(set) var playhead = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isUnreadable = false

    var onTrim: (TrimMediaConverter, InputFile) -> Void = { _, _ in }
    var onFinish: () -> Void = {}
    private(set) var loading: Task<Void, Never>?
    private var observer: Any?

    /// `inputs` must be files `TrimMediaConverter` accepts.
    init(inputs: [InputFile], plays: Bool = true) {
        self.inputs = inputs
        player = plays ? AVPlayer() : nil
        observer = player?.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.played(to: time.seconds) }
        }
        show(0)
    }

    var input: InputFile { inputs[index] }
    var isSound: Bool { input.audio != nil }
    var hasMore: Bool { index + 1 < inputs.count }
    var isUnchanged: Bool { start <= 0 && end >= duration }
    var canTrim: Bool { duration > 0 && !isUnchanged }

    func setStart(_ seconds: Double) {
        guard duration > 0, seconds.isFinite else { return }
        start = min(max(seconds, 0), max(0, end - Self.minimumLength))
        look(at: start)
    }

    func setEnd(_ seconds: Double) {
        guard duration > 0, seconds.isFinite else { return }
        end = max(min(seconds, duration), min(duration, start + Self.minimumLength))
        look(at: end)
    }

    func reset() {
        end = duration
        setStart(0)
    }

    // MARK: Playing

    /// Plays the part that will be kept.
    func togglePlaying() {
        guard let player, duration > 0 else { return }
        if isPlaying { return pause() }
        let from = playhead >= start && playhead < end - 0.05 ? playhead : start
        player.seek(to: Self.time(from), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        isPlaying = true
    }

    private func pause() {
        player?.pause()
        isPlaying = false
    }

    private func look(at seconds: Double) {
        pause()
        playhead = seconds
        player?.seek(to: Self.time(seconds), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func played(to seconds: Double) {
        guard isPlaying, seconds.isFinite else { return }
        playhead = min(seconds, end)
        if seconds >= end { pause() }
    }

    // MARK: Finishing

    func trim() {
        guard canTrim else { return }
        onTrim(TrimMediaConverter(start: start, end: end), input)
        advance()
    }

    func skip() { advance() }
    func cancel() { onFinish() }

    /// Stops the sound and lets go of the file.
    func stop() {
        loading?.cancel()
        pause()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player?.replaceCurrentItem(with: nil)
    }

    private func advance() {
        guard hasMore else { return onFinish() }
        show(index + 1)
    }

    private func show(_ newIndex: Int) {
        pause()
        index = newIndex
        (duration, start, end, playhead, isUnreadable) = (0, 0, 0, 0, false)
        let url = input.url
        player?.replaceCurrentItem(with: AVPlayerItem(url: url))
        loading?.cancel()
        loading = Task { [weak self] in
            let seconds = await TrimMediaConverter.duration(of: url)
            guard !Task.isCancelled, let self else { return }
            guard let seconds else { return self.isUnreadable = true }
            self.duration = seconds
            self.end = seconds
        }
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
}

/// Times as people write them: 7.5, 1:07.5, 1:02:07.5.
enum TimeText {
    static func string(_ seconds: Double) -> String {
        let tenths = Int((max(seconds, 0) * 10).rounded())
        let (hours, minutes, rest) = (tenths / 36_000, tenths / 600 % 60, tenths % 600)
        let tail = String(format: "%02d.%d", rest / 10, rest % 10)
        return hours > 0 ? String(format: "%d:%02d:", hours, minutes) + tail : "\(minutes):\(tail)"
    }

    static func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total
    }
}

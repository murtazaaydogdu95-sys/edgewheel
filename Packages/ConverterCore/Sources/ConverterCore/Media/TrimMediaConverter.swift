import AudioToolbox
import AVFoundation
import Foundation

/// Keeps the part of a video or sound file between two times.
///
/// Videos, and AAC or lossless sound in M4A, are copied without re-encoding.
/// A copied video can only be cut at a key frame, so its file may still hold
/// a moment from before the start, which players skip. WAV, AIFF, CAF and
/// FLAC and MP3 are written again in the same format; other sound becomes an M4A.
public struct TrimMediaConverter: Converter {
    /// Seconds from the beginning of the original.
    public let start: Double
    public let end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public var id: String { "media.trim" }
    public var title: String { "Trim" }
    public var role: ConverterRole { .tool }
    public var isAvailable: Bool { true }

    public func accepts(_ input: InputFile) -> Bool {
        MediaTypes.isMovie(input) || (MediaTypes.isAudio(input) && input.audio != nil)
    }

    public func output(for input: InputFile) -> OutputSpec {
        let fileExtension = MediaTypes.isMovie(input) ? passthroughContainer(for: input).fileExtension
                                                      : Self.rewrittenFormat(for: input)?.fileExtension ?? "m4a"
        return OutputSpec(fileExtension: fileExtension, nameSuffix: " (trimmed)")
    }

    /// The format a sound file is written in; nil when it's copied as is.
    static func rewrittenFormat(for input: InputFile) -> AudioFormat? {
        switch (input.url.pathExtension.lowercased(), input.audio?.formatID) {
        case ("m4a", kAudioFormatMPEG4AAC), ("m4a", kAudioFormatAppleLossless): return nil
        case ("wav", kAudioFormatLinearPCM): return .wav
        case ("aif", kAudioFormatLinearPCM), ("aiff", kAudioFormatLinearPCM), ("aifc", kAudioFormatLinearPCM): return .aiff
        case ("caf", kAudioFormatLinearPCM): return .caf
        case (_, kAudioFormatFLAC): return AudioFormat.flac.isEncodable ? .flac : .m4a
        case (_, kAudioFormatMPEGLayer3): return .mp3
        default: return .m4a
        }
    }

    /// How long a file plays, in seconds; nil when it can't be read.
    public static func duration(of url: URL) async -> Double? {
        guard let seconds = try? await AVURLAsset(url: url).load(.duration).seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    public func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        let name = input.url.lastPathComponent
        guard let duration = await Self.duration(of: input.url) else { throw ConversionError.unreadableInput(input.url) }
        let from = max(0, start), to = min(end, duration)
        guard to > from else { throw ConversionError.unsupported("There is nothing left of \(name) between those times.") }
        guard from > 0 || to < duration else { throw ConversionError.nothingToDo("That is all of \(name); there is nothing to trim.") }
        let range = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 90_000),
                                end: CMTime(seconds: to, preferredTimescale: 90_000))

        if !MediaTypes.isMovie(input), let format = Self.rewrittenFormat(for: input) {
            guard let info = input.audio else { throw ConversionError.unreadableInput(input.url) }
            // Decoders may pad the end, so stop at the source's last real frame.
            let wanted = Int64((range.duration.seconds * info.sampleRate).rounded())
            let left = info.exactFrames.map { $0 - Int64((from * info.sampleRate).rounded()) } ?? wanted
            guard left > 0 else { throw ConversionError.unsupported("There is nothing left of \(name) between those times.") }
            try await AudioExport.run(from: input.url, to: destination, format: format, sourceBits: info.bitsPerSample,
                                      exactLength: (info.sampleRate, min(wanted, left)), range: range,
                                      bitRate: options.audioBitRate, progress: progress)
            return
        }
        let type = MediaTypes.isMovie(input) ? passthroughContainer(for: input).type : .m4a
        let session = try await passthroughSession(for: AVURLAsset(url: input.url), as: type, to: destination)
        session.timeRange = range
        try await ExportSessionRunner(session).run(progress: progress)
    }
}

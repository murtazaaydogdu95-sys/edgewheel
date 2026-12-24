import CLame
import Foundation

/// Writes MP3 with LAME: macOS plays MP3 but has no encoder for it.
final class MP3Writer {
    private let lame: OpaquePointer
    private let file: FileHandle
    private let channels: Int
    private var buffer = [UInt8]()

    /// `kbps` is the constant bit rate, up to 320.
    init(url: URL, sampleRate: Double, channels: Int, kbps: Int) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw ConversionError.encoderFailed("creating MP3")
        }
        file = try FileHandle(forWritingTo: url)
        guard let lame = lame_init() else { throw ConversionError.encoderFailed("couldn't start the MP3 encoder") }
        self.lame = lame
        self.channels = channels
        // It would print its remarks to the console.
        lame_set_errorf(lame, nil)
        lame_set_debugf(lame, nil)
        lame_set_msgf(lame, nil)
        lame_set_in_samplerate(lame, Int32(sampleRate))
        lame_set_num_channels(lame, Int32(channels))
        lame_set_mode(lame, channels == 1 ? MONO : JOINT_STEREO)
        lame_set_brate(lame, Int32(min(max(kbps, 32), 320)))
        lame_set_quality(lame, 2)
        // The first frame holds the exact length, so players add no silence.
        lame_set_bWriteVbrTag(lame, 1)
        guard lame_init_params(lame) >= 0 else {
            throw ConversionError.encoderFailed("MP3 doesn't support this audio (\(Int(sampleRate)) Hz)")
        }
    }

    deinit {
        lame_close(lame)
        try? file.close()
    }

    /// Adds interleaved samples.
    func write(_ samples: UnsafePointer<Float>, frames: Int) throws {
        // LAME's stated worst case.
        reserve(frames * 5 / 4 + 7200)
        let size = Int32(buffer.count)
        let count = channels == 1
            ? lame_encode_buffer_ieee_float(lame, samples, samples, Int32(frames), &buffer, size)
            : lame_encode_buffer_interleaved_ieee_float(lame, samples, Int32(frames), &buffer, size)
        try append(count)
    }

    func finish() throws {
        reserve(7200)
        try append(lame_encode_flush(lame, &buffer, Int32(buffer.count)))
        let size = lame_get_lametag_frame(lame, &buffer, buffer.count)
        guard size > 0, size <= buffer.count else { return }
        try file.seek(toOffset: 0)
        try file.write(contentsOf: buffer[0..<size])
    }

    private func reserve(_ size: Int) {
        if buffer.count < size { buffer = [UInt8](repeating: 0, count: size) }
    }

    private func append(_ count: Int32) throws {
        guard count >= 0 else { throw ConversionError.encoderFailed("writing MP3 (\(count))") }
        if count > 0 { try file.write(contentsOf: buffer[0..<Int(count)]) }
    }
}

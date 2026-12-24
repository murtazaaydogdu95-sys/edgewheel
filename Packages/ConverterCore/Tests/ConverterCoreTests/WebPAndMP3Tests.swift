import AVFoundation
import ImageIO
import XCTest
@testable import ConverterCore

/// The two encoders macOS doesn't have: libwebp and LAME.
final class WebPAndMP3Tests: XCTestCase {
    var folder: URL!

    override func setUp() async throws { folder = try makeTemporaryFolder("Encoders") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Samples.sRGB,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return bytes.map(Int.init)
    }

    func testWebPKeepsColoursAndTransparency() async throws {
        let png = folder.appendingPathComponent("card.png")
        try Samples.write([Samples.testCard(alpha: true)], type: "public.png", to: png)
        let output = try await JobRunner.run(ImageFormatConverter(format: .webp), on: InputFile(url: png))
        XCTAssertEqual(output.lastPathComponent, "card.webp")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "org.webmproject.webp")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual([image.width, image.height], [320, 200])
        for (x, y, expected) in [(40, 30, [255, 0, 0, 255]), (280, 30, [0, 0, 255, 255]), (280, 170, [0, 0, 0, 0])] {
            let actual = try pixel(image, x, y)
            XCTAssertTrue(zip(actual, expected).allSatisfy { abs($0 - $1) <= 6 }, "\(x),\(y): \(actual), expected \(expected)")
        }
    }

    func testWebPQualityChangesTheSize() throws {
        let image = ImageEditTests.noise(width: 300, height: 200)
        let low = try WebPWriter.encode(image, quality: 0.2) { _ in }, high = try WebPWriter.encode(image, quality: 0.95) { _ in }
        XCTAssertLessThan(low.count * 2, high.count)
    }

    func testWebPRefusesImagesThatAreTooWide() async throws {
        let png = folder.appendingPathComponent("wide.png")
        try Samples.write([Samples.testCard(width: 16_400, height: 4)], type: "public.png", to: png)
        do {
            _ = try await JobRunner.run(ImageFormatConverter(format: .webp), on: InputFile(url: png))
            XCTFail("should be refused")
        } catch { XCTAssertTrue(error.localizedDescription.contains("16383"), error.localizedDescription) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["wide.png"])
    }

    /// The loudest frequency's share is enough to tell a tone from noise:
    /// counts how often the sound crosses zero.
    private func crossings(_ url: URL) throws -> (perSecond: Double, peak: Float) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0], count = Int(buffer.frameLength)
        var crossings = 0, peak: Float = 0
        for index in 1..<count {
            if (samples[index - 1] < 0) != (samples[index] < 0) { crossings += 1 }
            peak = max(peak, abs(samples[index]))
        }
        return (Double(crossings) / Double(count) * file.processingFormat.sampleRate, peak)
    }

    func testMP3HasTheSoundAndLengthOfTheOriginal() async throws {
        for rate in [22_050.0, 44_100, 48_000, 96_000] {
            let wav = folder.appendingPathComponent("tone\(Int(rate)).wav")
            try MediaSamples.writeTone(to: wav, seconds: 1.5, bits: 16, rate: rate)
            let output = try await JobRunner.run(AudioConverter(.mp3, from: .audio), on: InputFile(url: wav))
            let info = try XCTUnwrap(AudioInfo(url: output))
            // Below 32 kHz AudioToolbox counts one block of 576 too many; the
            // tag in the file is right (ffmpeg reads the exact length).
            let accuracy = rate < 32_000 ? 577 / rate : 0.001
            XCTAssertEqual(fourCC(info.formatID), ".mp3")
            XCTAssertEqual(info.channels, 2)
            XCTAssertEqual(info.sampleRate, min(rate, 48_000))
            XCTAssertEqual(info.duration(ofFormat: .mp3), 1.5, accuracy: accuracy, "\(rate) Hz")
            let sound = try crossings(output)
            XCTAssertEqual(sound.perSecond, 880, accuracy: 12, "\(rate) Hz: a 440 Hz tone")
            XCTAssertEqual(sound.peak, 0.4, accuracy: 0.03)
            let back = folder.appendingPathComponent("back\(Int(rate)).mp3")
            try FileManager.default.copyItem(at: output, to: back)
            let decoded = try await JobRunner.run(AudioConverter(.wav, from: .audio), on: InputFile(url: back))
            XCTAssertEqual(try XCTUnwrap(AudioInfo(url: decoded)).duration, 1.5, accuracy: accuracy, "back to WAV")
            XCTAssertFalse(AudioConverter(.mp3, from: .audio).accepts(try InputFile(url: output)), "MP3 → MP3 is pointless")
        }
    }

    func testMP3FollowsTheBitRate() async throws {
        let wav = folder.appendingPathComponent("tone.wav")
        try MediaSamples.writeTone(to: wav, seconds: 4, bits: 16, noisy: true)
        var sizes: [Int] = []
        for rate in [128, 320] {
            let output = try await JobRunner.run(AudioConverter(.mp3, from: .audio), on: InputFile(url: wav), options: ConversionOptions(audioBitRate: rate))
            sizes.append(try XCTUnwrap(output.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        }
        XCTAssertEqual(Double(sizes[0]), 128_000 / 8 * 4, accuracy: 3000)
        XCTAssertEqual(Double(sizes[1]), 320_000 / 8 * 4, accuracy: 5000)
    }

    func testMonoBecomesMonoMP3() async throws {
        let wav = folder.appendingPathComponent("tone.wav"), mono = folder.appendingPathComponent("mono.wav")
        try MediaSamples.writeTone(to: wav, seconds: 1, bits: 16)
        try await Subprocess.run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16", "-c", "1", wav.path, mono.path])
        let output = try await JobRunner.run(AudioConverter(.mp3, from: .audio), on: InputFile(url: mono))
        XCTAssertEqual(AudioInfo(url: output)?.channels, 1)
        XCTAssertEqual(try crossings(output).perSecond, 880, accuracy: 12)
    }

    func testTrimmedMP3StaysMP3() async throws {
        let wav = folder.appendingPathComponent("tone.wav")
        try MediaSamples.writeTone(to: wav, seconds: 3, bits: 16)
        let mp3 = try await JobRunner.run(AudioConverter(.mp3, from: .audio), on: InputFile(url: wav))
        let output = try await JobRunner.run(TrimMediaConverter(start: 1, end: 2.25), on: InputFile(url: mp3))
        XCTAssertEqual(output.lastPathComponent, "tone (trimmed).mp3")
        XCTAssertEqual(try XCTUnwrap(AudioInfo(url: output)).duration(ofFormat: .mp3), 1.25, accuracy: 0.01)
    }
}

import AVFoundation
import XCTest
@testable import ConverterCore

final class TrimTests: XCTestCase {
    var folder: URL!

    override func setUp() async throws { folder = try makeTemporaryFolder("Trim") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func duration(_ url: URL) async throws -> Double { try await AVURLAsset(url: url).load(.duration).seconds }

    /// The shade of the fixture's moving half at `seconds`: 0 at the start, 255 at the end.
    private func shade(_ url: URL, at seconds: Double) async throws -> Int {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        return Int(pixels[(image.height / 2) * context.bytesPerRow + (image.width * 3 / 4) * 4 + 1])
    }

    func testVideoKeepsOnlyTheChosenPart() async throws {
        let silent = folder.appendingPathComponent("silent.mov"), tone = folder.appendingPathComponent("tone.wav")
        try await MediaSamples.writeVideo(to: silent, width: 320, height: 240, seconds: 4)
        try MediaSamples.writeTone(to: tone, seconds: 4, bits: 16)
        let aac = folder.appendingPathComponent("tone.m4a")
        try await Subprocess.run("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", tone.path, aac.path])
        for (name, type) in [("clip.mp4", AVFileType.mp4), ("clip.mov", .mov)] {
            let clip = folder.appendingPathComponent(name)
            try await MediaSamples.mux(video: silent, audio: aac, to: clip, fileType: type)
            let before = try Data(contentsOf: clip)
            let output = try await JobRunner.run(TrimMediaConverter(start: 1.5, end: 3), on: InputFile(url: clip))
            XCTAssertEqual(output.lastPathComponent, "clip (trimmed).\(clip.pathExtension)")
            let length = try await duration(output)
            XCTAssertEqual(length, 1.5, accuracy: 0.1, name)
            let asset = AVURLAsset(url: output)
            let tracks = try await asset.load(.tracks).map(\.mediaType)
            XCTAssertEqual(Set(tracks), [.video, .audio], name)
            let wanted = try await shade(clip, at: 1.6), got = try await shade(output, at: 0.1)
            XCTAssertEqual(got, wanted, accuracy: 8, "\(name) starts at the chosen moment, not at the key frame before it")
            XCTAssertEqual(try Data(contentsOf: clip), before)
        }
    }

    func testSoundKeepsItsFormatAndExactLength() async throws {
        let wav = folder.appendingPathComponent("tone.wav")
        try MediaSamples.writeTone(to: wav, seconds: 3, bits: 24)
        var files = [wav]
        for (name, args) in [("aac.m4a", ["-f", "m4af", "-d", "aac"]), ("lossless.m4a", ["-f", "m4af", "-d", "alac"]),
                             ("tone.aiff", ["-f", "AIFF", "-d", "BEI16"]), ("tone.flac", ["-f", "flac", "-d", "flac"]),
                             ("tone.caf", ["-f", "caff", "-d", "LEI16"]), ("raw.aac", ["-f", "adts", "-d", "aac"])] {
            let url = folder.appendingPathComponent(name)
            try await Subprocess.run("/usr/bin/afconvert", args + [wav.path, url.path])
            files.append(url)
        }
        for url in files {
            let input = try InputFile(url: url)
            let output = try await JobRunner.run(TrimMediaConverter(start: 0.5, end: 1.75), on: input)
            let result = try XCTUnwrap(InputFile(url: output).audio, output.lastPathComponent)
            XCTAssertEqual(result.duration, 1.25, accuracy: 0.06, url.lastPathComponent)
            if url.pathExtension != "aac" {
                XCTAssertEqual(output.pathExtension, url.pathExtension)
                XCTAssertEqual(result.formatID, input.audio?.formatID, url.lastPathComponent)
            }
            if ["wav", "aiff", "caf", "flac"].contains(url.pathExtension) {
                XCTAssertEqual(result.exactFrames, 55_125, url.lastPathComponent)
                XCTAssertEqual(result.bitsPerSample, input.audio?.bitsPerSample, url.lastPathComponent)
            }
        }
    }

    func testTheSoundStartsAtTheChosenMoment() async throws {
        // One second of silence, then one second of full-scale samples.
        let url = folder.appendingPathComponent("step.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                                                   AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
            buffer.frameLength = 88_200
            for i in 0..<88_200 { buffer.floatChannelData![0][i] = i < 44_100 ? 0 : 0.5 }
            try file.write(from: buffer)
        }
        let output = try await JobRunner.run(TrimMediaConverter(start: 0.75, end: 1.5), on: InputFile(url: url))
        let file = try AVAudioFile(forReading: output)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        let step = try XCTUnwrap(samples.firstIndex { $0 > 0.25 })
        XCTAssertEqual(Double(step), 11_025, accuracy: 2)
    }

    func testRangesThatMakeNoSenseLeaveNoFile() async throws {
        let wav = folder.appendingPathComponent("tone.wav")
        try MediaSamples.writeTone(to: wav, seconds: 1, bits: 16)
        let input = try InputFile(url: wav)
        for (start, end) in [(0.0, 1.0), (0.5, 0.5), (0.8, 0.2), (5, 6)] {
            do {
                _ = try await JobRunner.run(TrimMediaConverter(start: start, end: end), on: input)
                XCTFail("\(start)–\(end) should fail")
            } catch {}
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["tone.wav"])
    }
}

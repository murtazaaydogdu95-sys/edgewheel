import AVFoundation
import ConverterCore
import SwiftUI
import XCTest
@testable import ConverterApp

@MainActor
final class TrimEditorTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws { folder = try makeTemporaryFolder("TrimEditor") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func tone(_ name: String, seconds: Double) throws -> InputFile {
        let url = folder.appendingPathComponent(name)
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                                                   AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * 44_100)))
            buffer.frameLength = buffer.frameCapacity
            try file.write(from: buffer)
        }
        return try InputFile(url: url)
    }

    func testTimesStayInOrderAndInsideTheFile() async throws {
        let model = TrimEditorModel(inputs: [try tone("a.wav", seconds: 10)], plays: false)
        XCTAssertFalse(model.canTrim, "not before the length is known")
        await model.loading?.value
        XCTAssertEqual(model.duration, 10, accuracy: 0.01)
        XCTAssertFalse(model.canTrim, "nothing chosen yet")
        model.setStart(-3)
        XCTAssertEqual(model.start, 0)
        model.setEnd(99)
        XCTAssertEqual(model.end, model.duration)
        model.setEnd(4)
        model.setStart(8)
        XCTAssertEqual(model.start, 3.9, accuracy: 0.001, "can't pass the end")
        model.setEnd(1)
        XCTAssertEqual(model.end, 4, accuracy: 0.001, "can't pass the start")
        XCTAssertTrue(model.canTrim)
        model.reset()
        XCTAssertTrue(model.isUnchanged)
    }

    func testEachFileIsTrimmedOrSkippedThroughTheQueue() async throws {
        let queue = JobQueue()
        let controller = TrimEditorController(queue: queue)
        controller.showsWindow = false
        controller.open(try [tone("a.wav", seconds: 2), tone("b.wav", seconds: 2), tone("c.wav", seconds: 2)])
        let model = try XCTUnwrap(controller.model)
        for step in 0..<3 {
            await model.loading?.value
            XCTAssertEqual(model.index, step)
            XCTAssertTrue(model.isUnchanged, "every file starts whole")
            model.setStart(0.5)
            step == 1 ? model.skip() : model.trim()
        }
        XCTAssertNil(controller.model)
        try await waitUntilIdle(queue)
        XCTAssertEqual(try folderContents(folder), ["a (trimmed).wav", "a.wav", "b.wav", "c (trimmed).wav", "c.wav"])
        let result = try InputFile(url: folder.appendingPathComponent("a (trimmed).wav"))
        XCTAssertEqual(try XCTUnwrap(result.audio).duration, 1.5, accuracy: 0.01)
    }

    func testPlayingStopsAtTheChosenEnd() async throws {
        let model = TrimEditorModel(inputs: [try tone("silence.wav", seconds: 3)])
        await model.loading?.value
        model.setEnd(1.2)
        model.setStart(0.6)
        model.togglePlaying()
        XCTAssertTrue(model.isPlaying)
        let deadline = Date().addingTimeInterval(10)
        while model.isPlaying, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.isPlaying)
        XCTAssertEqual(model.playhead, 1.2, accuracy: 0.01)
        model.stop()
        XCTAssertNil(model.player?.currentItem, "the file is let go")
    }

    func testAVideoOpensInTheWindow() async throws {
        // Two frames of a second each, turned into a real MP4.
        let frame = try XCTUnwrap(CGImageSourceCreateWithURL(makeImage("frame.png", in: folder).url as CFURL, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let gif = folder.appendingPathComponent("clip.gif")
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(gif as CFURL, "com.compuserve.gif" as CFString, 2, nil))
        for _ in 0..<2 {
            CGImageDestinationAddImage(writer, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let converter = try XCTUnwrap(ConverterRegistry.standard.converter(id: "image.video.mp4"))
        let clip = try await JobRunner.run(converter, on: InputFile(url: gif))
        let model = TrimEditorModel(inputs: [try InputFile(url: clip)])
        await model.loading?.value
        XCTAssertFalse(model.isSound)
        XCTAssertEqual(model.duration, 2, accuracy: 0.2)
        try render(TrimEditorView(model: model), size: CGSize(width: 760, height: 420), name: "trim-video")
        model.stop()
    }

    func testTimeText() {
        XCTAssertEqual([0, 7.54, 59.96, 67.5, 3727.5].map(TimeText.string), ["0:00.0", "0:07.5", "1:00.0", "1:07.5", "1:02:07.5"])
        XCTAssertEqual(["7.5", "7,5", "1:07.5", "1:02:07.5", " 12 "].map(TimeText.seconds), [7.5, 7.5, 67.5, 3727.5, 12])
        for bad in ["", "a", "1:", "-3", "1:2:3:4", "1e5", "1.2.3"] { XCTAssertNil(TimeText.seconds(bad), bad) }
    }

    func testTheWheelOffersTrimForSoundButNotShortcuts() async throws {
        let registry = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.registry)
        let input = try tone("a.wav", seconds: 1)
        XCTAssertTrue(registry.converters(for: [input]).contains { $0.id == "media.trim" })
        XCTAssertFalse(registry.converters(for: [try makeImage("p.png", in: folder)]).contains { $0.id == "media.trim" })
        let shortcuts = await IntentSupport.conversions()
        XCTAssertFalse(shortcuts.contains { $0.id == "media.trim" }, "it opens a window")
    }

    /// Pictures of the new windows and ring, for a look by eye.
    func testRenderSnapshots() async throws {
        let trim = TrimEditorModel(inputs: try [tone("Interview.wav", seconds: 95), tone("b.wav", seconds: 1)], plays: false)
        await trim.loading?.value
        trim.setStart(12.3)
        trim.setEnd(71)
        try render(TrimEditorView(model: trim), size: CGSize(width: 760, height: 360), name: "trim")

        for name in ["IMG_2.txt", "IMG_10.txt", "IMG_1.txt", "Trip 3.txt"] { try "x".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let rename = RenameModel(urls: ["IMG_2.txt", "IMG_10.txt", "IMG_1.txt"].map { folder.appendingPathComponent($0) })
        rename.rule.name = "Trip"
        try render(RenameView(model: rename), size: CGSize(width: 620, height: 340), name: "rename")

        let suite = "ConverterTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, loginItem: FakeLoginItem())
        ["image.jpeg", "image.resize.1920", "image.stripMetadata", "action.rename", "action.share.mail"].forEach(settings.addFavorite)
        try render(FavoritesSettingsView(settings: settings, registry: .standard), size: CGSize(width: 500, height: 420), name: "favorites-settings")
        let wheel = RadialMenuModel()
        wheel.favorites = { settings.favorites }
        wheel.lastUsed = { "archive.create.zip" }
        wheel.isPresented = true
        wheel.setMode(.favorites)
        wheel.load([try makeImage("IMG_2041.png", in: folder, width: 3000, height: 2000).url])
        wheel.moveSelection(by: 1)
        try render(RadialMenuView(model: wheel), size: CGSize(width: wheel.geometry.panelSide, height: wheel.geometry.panelSide), name: "favorites-ring")
    }

    private func render(_ view: some View, size: CGSize, name: String) throws {
        let host = NSHostingView(rootView: view.background(Color(white: 0.93)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let out = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(AppInfo.name)/Snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
    }
}

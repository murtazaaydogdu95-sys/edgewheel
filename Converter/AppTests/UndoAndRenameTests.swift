import ConverterCore
import ImageIO
import XCTest
@testable import ConverterApp

@MainActor
final class UndoAndRenameTests: XCTestCase {
    private var folder: URL!
    private var trash: URL!
    private var reports: [String] = []

    override func setUp() async throws {
        folder = try makeTemporaryFolder("Undo")
        trash = try makeTemporaryFolder("Trash")
        reports = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: trash)
    }

    private func history() -> UndoHistory {
        let history = UndoHistory()
        history.trash = { [unowned self] url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        }
        history.report = { [unowned self] title, detail in reports.append("\(title): \(detail)") }
        return history
    }

    @discardableResult
    private func file(_ name: String, _ text: String? = nil) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text ?? name).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func text(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func moves(_ names: [(String, String)]) -> [FileMove] {
        names.map { FileMove(from: folder.appendingPathComponent($0.0), to: folder.appendingPathComponent($0.1)) }
    }

    // MARK: Results

    func testABatchGoesToTheTrashTogetherAndOriginalsStay() async throws {
        let queue = JobQueue(), history = history()
        queue.onBatchFinished = { history.recordResults($0) }
        history.onTrashed = { queue.forget($0) }
        let inputs = try (1...25).map { try makeImage("p\($0).png", in: folder, width: 20, height: 20) }
        let jpeg = try XCTUnwrap(ConverterRegistry.standard.converter(id: "image.jpeg"))
        queue.enqueue(jpeg, on: [inputs[0]])
        try await waitUntilIdle(queue)
        XCTAssertEqual(history.title, "Move Result “p1.jpg” to Trash")
        queue.enqueue(jpeg, on: inputs)
        XCTAssertEqual(history.title, "Move Result “p1.jpg” to Trash", "the new batch isn't finished yet")
        try await waitUntilIdle(queue)

        XCTAssertEqual(history.title, "Move Last 25 Results to Trash", "more than the job list keeps")
        history.undo()
        XCTAssertEqual(try folderContents(folder).filter { $0.hasSuffix(".jpg") }, ["p1.jpg"], "the earlier batch stays")
        XCTAssertEqual(try folderContents(folder).filter { $0.hasSuffix(".png") }.count, 25)
        XCTAssertEqual(try folderContents(trash).count, 25)
        XCTAssertEqual(queue.jobs.count, 1)
        history.undo()
        XCTAssertNil(history.title)
        XCTAssertEqual(reports, [])
    }

    func testFailedJobsAreNotOffered() async throws {
        let queue = JobQueue(), history = history()
        queue.onBatchFinished = { history.recordResults($0) }
        queue.enqueue(FailingConverter(), on: [try makeImage("p.png", in: folder)])
        try await waitUntilIdle(queue)
        XCTAssertNil(history.title)
    }

    func testChangedReplacedAndDeletedResultsAreLeftAlone() throws {
        let history = history()
        let same = try file("same.txt"), edited = try file("edited.txt"), replaced = try file("replaced.txt"), gone = try file("gone.txt")
        let extracted = folder.appendingPathComponent("extracted"), filled = folder.appendingPathComponent("filled")
        try file("extracted/a.txt")
        try file("filled/a.txt")
        history.recordResults([same, edited, replaced, gone, extracted, filled])
        let handle = try FileHandle(forWritingTo: edited)
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: edited.path)
        try FileManager.default.removeItem(at: replaced)
        try file("replaced.txt", "the user's own")
        try FileManager.default.removeItem(at: gone)
        try file("extracted/.DS_Store") // Finder looked inside
        try file("filled/mine.txt")

        history.undo()
        XCTAssertEqual(try folderContents(trash), ["extracted", "same.txt"])
        XCTAssertEqual(try folderContents(folder), ["edited.txt", "filled", "replaced.txt"])
        XCTAssertEqual(reports.count, 1)
        XCTAssertFalse(reports[0].contains("gone.txt"))
    }

    // MARK: Moves

    func testMoveGoesBackButNeverOverAnotherFile() throws {
        let history = history()
        let a = try file("a.txt"), b = try file("b.txt")
        try file("dest/a.txt", "already here")
        let performer = FileActionPerformer(shelf: nil, settings: nil, history: history)
        performer.chooseFolder = { [folder] in folder!.appendingPathComponent("dest") }
        performer.perform(.move, on: [a, b])
        XCTAssertEqual(history.title, "Undo Move of 2 Items")
        try file("b.txt", "new b")

        history.undo()
        XCTAssertEqual(try text("a.txt"), "a.txt")
        XCTAssertEqual(try text("dest/a.txt"), "already here")
        XCTAssertEqual(try text("b.txt"), "new b")
        XCTAssertEqual(try text("dest/b.txt"), "b.txt")
        XCTAssertEqual(reports.count, 1)
        XCTAssertNil(history.title)
    }

    // MARK: Renaming on disk

    func testChainsSwapsAndCapitals() throws {
        for name in ["1.txt", "2.txt", "3.txt", "x.txt", "y.txt", "z.txt", "photo.txt"] { try file(name) }
        let all = moves([("1.txt", "2.txt"), ("2.txt", "3.txt"), ("3.txt", "4.txt"), ("x.txt", "y.txt"), ("y.txt", "z.txt"),
                         ("z.txt", "x.txt"), ("photo.txt", "Photo.txt")])
        try FileRenamer.rename(all)
        XCTAssertEqual(try folderContents(folder), ["2.txt", "3.txt", "4.txt", "Photo.txt", "x.txt", "y.txt", "z.txt"])
        for move in all { XCTAssertEqual(try text(move.to.lastPathComponent), move.from.lastPathComponent) }

        try FileRenamer.rename(all.map { FileMove(from: $0.to, to: $0.from) })
        for name in try folderContents(folder) { XCTAssertEqual(try text(name), name, "back where it was") }
    }

    func testAFailurePutsEveryNameBack() throws {
        for name in ["a.txt", "b.txt", "c.txt", "d.txt", "taken.txt"] { try file(name) }
        XCTAssertThrowsError(try FileRenamer.rename(moves([("a.txt", "b.txt"), ("b.txt", "a.txt"), ("c.txt", "e.txt"), ("d.txt", "taken.txt")]))) {
            XCTAssertTrue($0.localizedDescription.contains("already exists"), $0.localizedDescription)
        }
        XCTAssertEqual(try folderContents(folder), ["a.txt", "b.txt", "c.txt", "d.txt", "taken.txt"])
        for name in try folderContents(folder) { XCTAssertEqual(try text(name), name) }
    }

    // MARK: New names

    func testNumbersFollowFinderOrderWithLeadingZeros() throws {
        let model = RenameModel(urls: try ["img10.jpg", "img2.JPG", "img1.jpg"].map { try file($0) })
        model.rule.name = "Holiday"
        model.rule.start = 9
        XCTAssertEqual(model.rows.map(\.url.lastPathComponent), ["img1.jpg", "img2.JPG", "img10.jpg"])
        XCTAssertEqual(model.rows.map(\.newName), ["Holiday 09.jpg", "Holiday 10.JPG", "Holiday 11.jpg"])
        model.rule.before = true
        XCTAssertEqual(model.rows[0].newName, "09 Holiday.jpg")
    }

    func testReplaceLeavesTheExtensionAndFolderNamesWhole() throws {
        try file("txt v1.2/inside")
        let model = RenameModel(urls: [try file("Txt notes.txt"), folder.appendingPathComponent("txt v1.2")])
        model.rule.kind = .replace
        XCTAssertFalse(model.canRename, "nothing to find yet")
        model.rule.find = "txt"
        model.rule.replacement = "My"
        XCTAssertEqual(model.rows.map(\.newName), ["My notes.txt", "My v1.2"])
        model.rule.matchCase = true
        XCTAssertEqual(model.rows.map(\.newName), ["Txt notes.txt", "My v1.2"])
    }

    func testClashesAndImpossibleNamesBlockRenaming() throws {
        let model = RenameModel(urls: [try file("a1.txt"), try file("a2.txt")])
        try file("B1.txt")
        model.rule.kind = .replace
        for (find, replacement, problems) in [("a", "b", 1), ("a", "x/", 2), ("a", ".", 2), ("1", "2", 1), ("a", String(repeating: "x", count: 300), 2)] {
            model.rule.find = find
            model.rule.replacement = replacement
            XCTAssertGreaterThanOrEqual(model.problemCount, problems, "\(find) → \(replacement)")
            model.rename()
        }
        XCTAssertEqual(try folderContents(folder), ["B1.txt", "a1.txt", "a2.txt"])
        model.rule.find = "a"
        model.rule.replacement = "c"
        XCTAssertTrue(model.canRename)
        try file("c1.txt", "appeared meanwhile")
        model.rename()
        XCTAssertEqual(try text("c1.txt"), "appeared meanwhile")
        XCTAssertEqual(try text("a2.txt"), "a2.txt")
    }

    func testDatesComeFromTheCameraOrTheFile() async throws {
        let photo = folder.appendingPathComponent("photo.jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(makeImage("plain.png", in: folder).url as CFURL, nil))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(destination, source, 0, [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:01 23:30:00"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let note = try file("note.txt")
        let created = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2023, month: 2, day: 3, hour: 12)))
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: note.path)

        let model = RenameModel(urls: [photo, note])
        model.rule.kind = .date
        XCTAssertFalse(model.canRename, "the dates aren't known yet")
        await model.loadDates()
        XCTAssertEqual(model.rows.map(\.newName), ["note 2023-02-03.txt", "photo 2024-05-01.jpg"])
    }

    func testTheWindowRenamesAndUndoRestores() throws {
        let history = history()
        let controller = RenameWindowController(history: history)
        controller.showsWindow = false
        controller.open([try file("a.txt"), try file("b.txt")])
        let model = try XCTUnwrap(controller.model)
        model.rule.name = "Note"
        model.rename()
        XCTAssertNil(controller.model, "closed when done")
        XCTAssertEqual(try folderContents(folder), ["Note 1.txt", "Note 2.txt"])
        XCTAssertEqual(history.title, "Undo Rename of 2 Items")
        history.undo()
        XCTAssertEqual(try folderContents(folder), ["a.txt", "b.txt"])
        XCTAssertEqual(try text("a.txt"), "a.txt")
    }
}

import CoreGraphics
import Foundation
import ImageIO

/// A picture a Markdown file refers to, on this Mac.
enum LocalPicture {
    /// The file `source` points at from `folder`; nil for web addresses and
    /// files that aren't there.
    static func file(_ source: String, in folder: URL) -> URL? {
        let path: String
        if source.hasPrefix("file://") { path = URL(string: source)?.path ?? "" }
        else if source.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil || source.hasPrefix("//") { return nil }
        else { path = source.removingPercentEncoding ?? source }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
        var isDirectory: ObjCBool = false
        guard !path.isEmpty, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return url.standardizedFileURL
    }

    /// The size to show it at, in points: its own, but no wider than a page.
    static func size(of file: URL, maximumWidth: CGFloat = 440) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, maximumWidth / CGFloat(image.width), 600 / CGFloat(image.height))
        return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    }
}

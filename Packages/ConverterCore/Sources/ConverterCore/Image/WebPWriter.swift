import Accelerate
import CoreGraphics
import CWebP
import Foundation

/// Writes WebP with libwebp: ImageIO reads WebP but can't write it.
enum WebPWriter {
    /// A WebP side holds at most 14 bits.
    static let maximumSide = Int(WEBP_MAX_DIMENSION)

    private final class Job {
        let progress: ProgressHandler
        init(_ progress: @escaping ProgressHandler) { self.progress = progress }
    }

    /// Lossy WebP of `image` at `quality` 0...1, transparency kept.
    static func encode(_ image: CGImage, quality: Double, progress: ProgressHandler) throws -> Data {
        let width = image.width, height = image.height
        guard width <= maximumSide, height <= maximumSide else {
            throw ConversionError.unsupported(
                "WebP images can be at most \(maximumSide) pixels wide or high; this one is \(width)×\(height).")
        }
        let alpha = ImageCodec.hasAlpha(image)
        var pixels = try rgba(image, alpha: alpha)

        var config = WebPConfig()
        var picture = WebPPicture()
        guard WebPConfigInit(&config) != 0, WebPPictureInit(&picture) != 0 else {
            throw ConversionError.encoderFailed("couldn't start the WebP encoder")
        }
        config.quality = Float(min(max(quality, 0), 1) * 100)
        // Sharper colour edges for a little more time, as in text and logos.
        config.use_sharp_yuv = 1
        picture.width = Int32(width)
        picture.height = Int32(height)
        defer { WebPPictureFree(&picture) }
        let imported = alpha ? WebPPictureImportRGBA(&picture, &pixels, Int32(width * 4))
                             : WebPPictureImportRGBX(&picture, &pixels, Int32(width * 4))
        guard imported != 0 else { throw ConversionError.encoderFailed("couldn't allocate image buffer") }
        pixels = []

        var output = WebPMemoryWriter()
        WebPMemoryWriterInit(&output)
        defer { WebPMemoryWriterClear(&output) }
        // Called on this thread during WebPEncode; returning 0 stops it.
        picture.progress_hook = { percent, picture in
            if Task.isCancelled { return 0 }
            if let data = picture?.pointee.user_data {
                Unmanaged<Job>.fromOpaque(data).takeUnretainedValue().progress(Double(percent) / 100 * 0.95)
            }
            return 1
        }
        picture.writer = WebPMemoryWrite
        let encoded = withoutActuallyEscaping(progress) { progress in
            let job = Job(progress)
            picture.user_data = Unmanaged.passUnretained(job).toOpaque()
            return withExtendedLifetime(job) {
                withUnsafeMutablePointer(to: &output) { pointer in
                    picture.custom_ptr = UnsafeMutableRawPointer(pointer)
                    return WebPEncode(&config, &picture)
                }
            }
        }
        try Task.checkCancellation()
        guard encoded != 0, let bytes = output.mem else {
            throw ConversionError.encoderFailed("WebP encoder error \(picture.error_code.rawValue)")
        }
        return Data(bytes: bytes, count: output.size)
    }

    /// 8-bit sRGB pixels, not premultiplied, as WebP stores them.
    private static func rgba(_ image: CGImage, alpha: Bool) throws -> [UInt8] {
        let width = image.width, height = image.height, rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        let info = (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        try pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: rowBytes, space: ImageCodec.sRGB, bitmapInfo: info) else {
                throw ConversionError.encoderFailed("couldn't allocate image buffer")
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard alpha else { return }
            var source = vImage_Buffer(data: buffer.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: rowBytes)
            var destination = source
            guard vImageUnpremultiplyData_RGBA8888(&source, &destination, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                throw ConversionError.encoderFailed("couldn't prepare the transparency")
            }
        }
        return pixels
    }
}

import CoreGraphics
import Foundation
import ImageIO

/// Single-channel float image (0…255) used for registration.
struct GrayImage {
    let width: Int
    let height: Int
    var pixels: [Float]

    init(width: Int, height: Int, pixels: [Float]) {
        precondition(pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, pixels: bytes.map(Float.init))
    }

    /// 2× box-filtered downsample.
    func halved() -> GrayImage {
        let w = max(1, width / 2), h = max(1, height / 2)
        var out = [Float](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { src in
            for y in 0..<h {
                let r0 = min(2 * y, height - 1) * width, r1 = min(2 * y + 1, height - 1) * width
                for x in 0..<w {
                    let x0 = min(2 * x, width - 1), x1 = min(2 * x + 1, width - 1)
                    out[y * w + x] = (src[r0 + x0] + src[r0 + x1] + src[r1 + x0] + src[r1 + x1]) * 0.25
                }
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// Bilinear sample at pixel-centre coordinates; nil outside the image.
    @inline(__always)
    func sample(_ x: Double, _ y: Double) -> Float? {
        guard x >= 0, y >= 0, x <= Double(width - 1), y <= Double(height - 1) else { return nil }
        let x0 = min(Int(x), max(0, width - 2)), y0 = min(Int(y), max(0, height - 2))
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
        let a = pixels[y0 * width + x0], b = pixels[y0 * width + x1]
        let c = pixels[y1 * width + x0], d = pixels[y1 * width + x1]
        return (a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy
    }
}

/// 8-bit premultiplied RGBA pixel buffer (alpha is always opaque here).
final class RGBABuffer {
    let width: Int
    let height: Int
    let colorSpace: CGColorSpace
    let data: UnsafeMutablePointer<UInt8>
    var bytesPerRow: Int { width * 4 }

    init?(width: Int, height: Int, colorSpace: CGColorSpace) {
        guard width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
        data = .allocate(capacity: width * height * 4)
        data.initialize(repeating: 0, count: width * height * 4)
    }

    convenience init?(_ image: CGImage, colorSpace: CGColorSpace) {
        self.init(width: image.width, height: image.height, colorSpace: colorSpace)
        guard let ctx = makeContext() else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    deinit { data.deallocate() }

    private static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    private func makeContext() -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                  space: colorSpace, bitmapInfo: Self.bitmapInfo)
    }

    func makeImage() -> CGImage? { makeContext()?.makeImage() }
}

enum ImageDecoding {
    static func source(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// Decodes upright (EXIF orientation applied), scaled so the long side is at most `maxPixels`.
    static func decode(_ url: URL, maxPixels: Int, preferEmbedded: Bool = false) -> CGImage? {
        guard let src = source(url) else { return nil }
        let opts: [CFString: Any] = [
            (preferEmbedded ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// A colour space that 8-bit RGBA contexts accept, preferring the image's own.
    static func workingColorSpace(for image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb, !CGColorSpaceUsesExtendedRange(cs),
           CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) != nil {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    }
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PanoramaError: LocalizedError, Equatable {
    case tooFewPhotos
    case unreadable(URL)
    case noOverlap(URL, URL)
    case tooMuchDrift
    case cancelled
    case writeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .tooFewPhotos: return "Select at least two overlapping photos to stitch."
        case .unreadable(let url): return "Couldn't read \(url.lastPathComponent)."
        case .noOverlap(let a, let b):
            return "Couldn't find where \(a.lastPathComponent) and \(b.lastPathComponent) overlap. Panorama frames need to overlap by roughly a quarter or more."
        case .tooMuchDrift: return "The frames drift too far apart to make a clean panorama."
        case .cancelled: return "Cancelled."
        case .writeFailed(let url): return "Couldn't save \(url.lastPathComponent)."
        }
    }
}

/// Stitches a sweep of overlapping photos (taken by rotating the camera) into one panorama.
///
/// Frames are projected onto a cylinder using the EXIF focal length, so that camera rotation
/// becomes translation; neighbouring frames are then registered coarse-to-fine, exposure
/// differences are evened out, and frames are blended with a feathered seam. The result is
/// cropped to the rectangle every part of which is covered by a photo.
public struct PanoramaStitcher {
    /// Long side (px) of the copies used to work out alignment.
    public var registrationSide = 1600
    /// Output is scaled down to stay within this many pixels.
    public var maxOutputPixels = 150_000_000
    /// Minimum correlation for two neighbouring frames to count as overlapping.
    public var minScore = 0.6

    public init() {}

    public struct Result {
        public let image: CGImage
        public let axis: PanAxis
        /// Frame order along the panorama (indices into the input).
        public let order: [Int]
    }

    /// `urls` should be in shooting order. `progress` is called with 0…1 and a short status.
    public func stitch(_ urls: [URL], progress: (Double, String) -> Void = { _, _ in },
                       isCancelled: () -> Bool = { false }) throws -> Result {
        guard urls.count >= 2 else { throw PanoramaError.tooFewPhotos }
        func check() throws { if isCancelled() { throw PanoramaError.cancelled } }

        // 1. Low-resolution copies for registration.
        progress(0, "Reading photos…")
        var infos: [PhotoInfo] = []
        for url in urls {
            guard let info = PhotoInfo.read(url) else { throw PanoramaError.unreadable(url) }
            infos.append(info)
        }
        let maxLong = Double(infos.map { max($0.width, $0.height) }.max()!)
        let regScale = min(1, Double(registrationSide) / maxLong)
        var grays: [GrayImage] = []
        for (i, info) in infos.enumerated() {
            try check()
            let px = Int((Double(max(info.width, info.height)) * regScale).rounded())
            guard let img = ImageDecoding.decode(info.url, maxPixels: px), let g = GrayImage(img)
            else { throw PanoramaError.unreadable(info.url) }
            grays.append(g)
            progress(0.15 * Double(i + 1) / Double(urls.count), "Reading photos…")
        }

        // 2. Rough alignment of the unprojected frames tells us which way the camera swept.
        progress(0.15, "Aligning…")
        var small = grays
        while let m = small.map({ max($0.width, $0.height) }).max(), m > 400 { small = small.map { $0.halved() } }
        var along = (h: 0.0, v: 0.0)
        for i in 1..<small.count {
            try check()
            guard let a = Registration.align(small[i - 1], small[i]) else {
                throw PanoramaError.noOverlap(urls[i - 1], urls[i])
            }
            along.h += abs(a.dx + Double(small[i].width - small[i - 1].width) / 2)
            along.v += abs(a.dy + Double(small[i].height - small[i - 1].height) / 2)
        }
        let axis: PanAxis = along.h >= along.v ? .horizontal : .vertical

        // 3. Precise alignment of the cylindrically projected frames, plus exposure gains.
        let warped = zip(grays, infos).map { g, info in
            CylinderProjection(width: Double(g.width), height: Double(g.height),
                               focal: info.focalPixels * Double(g.width) / Double(info.width), axis: axis).warp(g)
        }
        var centers = [(x: 0.0, y: 0.0)]
        var gains = [1.0]
        for i in 1..<warped.count {
            try check()
            let a = warped[i - 1], b = warped[i]
            guard let r = Registration.align(a, b, minOverlap: 0.1), r.score >= minScore,
                  axis == .horizontal ? abs(r.dy) < 0.5 * Double(a.height) : abs(r.dx) < 0.5 * Double(a.width) else {
                throw PanoramaError.noOverlap(urls[i - 1], urls[i])
            }
            let prev = centers[i - 1]
            centers.append((prev.x + r.dx + Double(b.width - a.width) / 2, prev.y + r.dy + Double(b.height - a.height) / 2))
            let means = Registration.overlapMeans(a, b, dx: Int(r.dx.rounded()), dy: Int(r.dy.rounded()))
            let ratio = means.map { $0.b > 1 ? $0.a / $0.b : 1 } ?? 1
            gains.append(gains[i - 1] * ratio)
            progress(0.15 + 0.15 * Double(i) / Double(warped.count - 1), "Aligning…")
        }
        let meanLog = gains.map { log($0) }.reduce(0, +) / Double(gains.count)
        gains = gains.map { min(1.6, max(0.6, exp(log($0) - meanLog))) }

        // 4. Output geometry at full resolution, then scaled to fit the pixel budget.
        struct Frame { var center: (along: Double, across: Double); var halfAlong: Double; var halfAcross: Double }
        func frame(_ i: Int, scale: Double) -> Frame {
            let info = infos[i]
            let p = CylinderProjection(width: Double(info.width) * scale, height: Double(info.height) * scale,
                                       focal: info.focalPixels * scale, axis: axis)
            let c = centers[i]
            let k = scale / regScale
            return Frame(center: axis == .horizontal ? (c.x * k, c.y * k) : (c.y * k, c.x * k),
                         halfAlong: p.halfAlong, halfAcross: p.halfAcross)
        }
        func bounds(_ frames: [Frame]) -> (alongLo: Double, alongHi: Double, acrossLo: Double, acrossHi: Double) {
            (frames.map { $0.center.along - $0.halfAlong }.min()!, frames.map { $0.center.along + $0.halfAlong }.max()!,
             frames.map { $0.center.across - $0.halfAcross }.max()!, frames.map { $0.center.across + $0.halfAcross }.min()!)
        }
        let full = bounds(infos.indices.map { frame($0, scale: 1) })
        let fullAlong = full.alongHi - full.alongLo, fullAcross = full.acrossHi - full.acrossLo
        guard fullAcross > 0.2 * Double(infos.map { axis == .horizontal ? $0.height : $0.width }.min()!) else {
            throw PanoramaError.tooMuchDrift
        }
        let outScale = min(1, (Double(maxOutputPixels) / (fullAlong * fullAcross)).squareRoot(), 65000 / fullAlong)
        let frames = infos.indices.map { frame($0, scale: outScale) }
        let b = bounds(frames)
        let outAlong = Int((b.alongHi - b.alongLo).rounded(.down)), outAcross = Int((b.acrossHi - b.acrossLo).rounded(.down))
        let order = infos.indices.sorted { frames[$0].center.along < frames[$1].center.along }

        // 5. Render each frame into the output, feathering across the middle of each overlap.
        var output: RGBABuffer?
        for (k, i) in order.enumerated() {
            try check()
            progress(0.3 + 0.65 * Double(k) / Double(order.count), "Blending \(k + 1) of \(order.count)…")
            let info = infos[i]
            let px = Int((Double(max(info.width, info.height)) * outScale).rounded())
            guard let img = ImageDecoding.decode(info.url, maxPixels: px) else { throw PanoramaError.unreadable(info.url) }
            if output == nil {
                let cs = ImageDecoding.workingColorSpace(for: img)
                output = axis == .horizontal ? RGBABuffer(width: outAlong, height: outAcross, colorSpace: cs)
                                             : RGBABuffer(width: outAcross, height: outAlong, colorSpace: cs)
            }
            guard let out = output, let src = RGBABuffer(img, colorSpace: out.colorSpace) else {
                throw PanoramaError.unreadable(info.url)
            }
            var feather: (start: Double, width: Double)?
            if k > 0 {
                let f = frames[i], p = frames[order[k - 1]]
                let lo = f.center.along - f.halfAlong, hi = p.center.along + p.halfAlong
                let width = max(2, min((hi - lo) * 0.9, 0.4 * f.halfAlong))
                feather = ((lo + hi) / 2 - width / 2, width)
            }
            let s = Double(img.width) / (Double(info.width) * outScale) // actual vs requested decode scale
            let proj = CylinderProjection(width: Double(img.width), height: Double(img.height),
                                          focal: info.focalPixels * outScale * s, axis: axis)
            Compositor.draw(src, projection: proj,
                            center: (frames[i].center.along - b.alongLo, frames[i].center.across - b.acrossLo),
                            feather: feather.map { ($0.start - b.alongLo, $0.width) },
                            gain: Float(gains[i]), into: out)
        }
        progress(0.97, "Finishing…")
        guard let image = output?.makeImage() else { throw PanoramaError.cancelled }
        progress(1, "Done")
        return Result(image: image, axis: axis, order: order)
    }

    /// Writes `image` as a JPEG, carrying over capture metadata (date, camera, GPS…) from `metadataSource`.
    public static func write(_ image: CGImage, to url: URL, metadataFrom metadataSource: URL?, quality: Double = 0.92) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PanoramaError.writeFailed(url)
        }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: 1]
        if let metadataSource, let src = ImageDecoding.source(metadataSource),
           let original = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = image.width
                exif[kCGImagePropertyExifPixelYDimension] = image.height
                props[kCGImagePropertyExifDictionary] = exif
            }
            var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            tiff[kCGImagePropertyTIFFOrientation] = 1
            tiff[kCGImagePropertyTIFFSoftware] = "Photo App Panorama"
            props[kCGImagePropertyTIFFDictionary] = tiff
            for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let v = original[key] { props[key] = v }
            }
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PanoramaError.writeFailed(url) }
    }
}

enum Compositor {
    /// Draws a cylindrically projected `src` centred at `center` (output pixels, along/across the
    /// pan axis). Inside `feather` the frame fades in over what is already there; beyond it, it covers.
    static func draw(_ src: RGBABuffer, projection p: CylinderProjection, center: (along: Double, across: Double),
                     feather: (start: Double, width: Double)?, gain: Float, into out: RGBABuffer) {
        let horizontal = p.axis == .horizontal
        let outAlongCount = horizontal ? out.width : out.height
        let alongLo = max(0, Int((center.along - p.halfAlong).rounded(.down)))
        let alongHi = min(outAlongCount, Int((center.along + p.halfAlong).rounded(.up)))
        guard alongHi > alongLo else { return }

        // Per along-axis position: source coordinate, across scale and blend weight.
        let n = alongHi - alongLo
        var srcAlong = [Double](repeating: 0, count: n)
        var acrossScale = [Double](repeating: 0, count: n)
        var weight = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let pos = Double(alongLo + i) + 0.5
            let u = p.unproject(along: pos - center.along)
            srcAlong[i] = u.along
            acrossScale[i] = u.acrossScale
            if let feather {
                weight[i] = Float(min(1, max(0, (pos - feather.start) / feather.width)))
            } else {
                weight[i] = 1
            }
        }

        let sw = src.width, sh = src.height
        let scx = Double(sw) / 2 - 0.5, scy = Double(sh) / 2 - 0.5
        let srcData = src.data, outData = out.data
        let outWidth = out.width
        let rows = out.height
        let chunk = 16
        DispatchQueue.concurrentPerform(iterations: (rows + chunk - 1) / chunk) { c in
            for oy in (c * chunk)..<min(rows, (c + 1) * chunk) {
                let xRange = horizontal ? alongLo..<alongHi : 0..<outWidth
                if !horizontal && (oy < alongLo || oy >= alongHi) { continue }
                for ox in xRange {
                    let ai = (horizontal ? ox : oy) - alongLo
                    let a = weight[ai]
                    if a <= 0 { continue }
                    let acrossPos = Double(horizontal ? oy : ox) + 0.5 - center.across
                    let fx: Double, fy: Double
                    if horizontal {
                        fx = srcAlong[ai] + scx
                        fy = acrossPos * acrossScale[ai] + scy
                    } else {
                        fx = acrossPos * acrossScale[ai] + scx
                        fy = srcAlong[ai] + scy
                    }
                    if fx < -0.5 || fy < -0.5 || fx > Double(sw) - 0.5 || fy > Double(sh) - 0.5 { continue }
                    let cx = min(max(fx, 0), Double(sw - 1)), cy = min(max(fy, 0), Double(sh - 1))
                    let x0 = Int(cx), y0 = Int(cy)
                    let x1 = min(x0 + 1, sw - 1), y1 = min(y0 + 1, sh - 1)
                    let wx = Float(cx - Double(x0)), wy = Float(cy - Double(y0))
                    let p00 = (y0 * sw + x0) * 4, p10 = (y0 * sw + x1) * 4
                    let p01 = (y1 * sw + x0) * 4, p11 = (y1 * sw + x1) * 4
                    let o = (oy * outWidth + ox) * 4
                    for ch in 0..<3 {
                        let top = Float(srcData[p00 + ch]) * (1 - wx) + Float(srcData[p10 + ch]) * wx
                        let bottom = Float(srcData[p01 + ch]) * (1 - wx) + Float(srcData[p11 + ch]) * wx
                        let v = min(255, (top * (1 - wy) + bottom * wy) * gain)
                        let old = Float(outData[o + ch])
                        outData[o + ch] = UInt8((old + (v - old) * a).rounded())
                    }
                    outData[o + 3] = 255
                }
            }
        }
    }
}

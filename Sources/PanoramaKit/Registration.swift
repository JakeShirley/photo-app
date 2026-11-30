import Foundation

/// Result of registering image `b` against image `a` with a pure translation.
public struct Alignment: Equatable, Sendable {
    /// Position of `b`'s top-left pixel in `a`'s pixel coordinates.
    public var dx: Double
    public var dy: Double
    /// Zero-mean normalised cross-correlation of the overlap (-1…1).
    public var score: Double
    /// Overlap area as a fraction of the smaller image's area.
    public var overlap: Double
}

/// Coarse-to-fine translational registration using zero-mean normalised cross-correlation.
/// An exhaustive search at a tiny pyramid level finds candidates anywhere in the overlap range,
/// which are then refined level by level up to full resolution with a sub-pixel finish.
enum Registration {
    static func align(_ a: GrayImage, _ b: GrayImage, minOverlap: Double = 0.1, coarseSide: Int = 64) -> Alignment? {
        var pyramid = [(a, b)]
        while max(pyramid.last!.0.width, pyramid.last!.0.height) > coarseSide,
              min(pyramid.last!.0.width, pyramid.last!.0.height, pyramid.last!.1.width, pyramid.last!.1.height) >= 16 {
            let (pa, pb) = pyramid.last!
            pyramid.append((pa.halved(), pb.halved()))
        }
        let top = pyramid.count - 1
        let candidates = coarseCandidates(pyramid[top].0, pyramid[top].1, minOverlap: minOverlap)
        guard !candidates.isEmpty else { return nil }

        // Refine every candidate to a mid level, then only the winner to full resolution.
        let mid = pyramid.lastIndex { max($0.0.width, $0.0.height) >= 256 } ?? 0
        var best: (dx: Int, dy: Int, score: Double)?
        for c in candidates {
            guard let r = refine(pyramid, from: top, to: mid, dx: c.dx, dy: c.dy, minOverlap: minOverlap) else { continue }
            if best == nil || r.score > best!.score { best = r }
        }
        guard let coarse = best,
              let fine = refine(pyramid, from: mid, to: 0, dx: coarse.dx, dy: coarse.dy, minOverlap: minOverlap)
        else { return nil }

        let minArea = minArea(a, b, minOverlap)
        func score(_ dx: Int, _ dy: Int) -> Double? { zncc(a, b, dx, dy, minArea: minArea)?.score }
        var sx = Double(fine.dx), sy = Double(fine.dy)
        if let l = score(fine.dx - 1, fine.dy), let r = score(fine.dx + 1, fine.dy) { sx += subpixel(l, fine.score, r) }
        if let u = score(fine.dx, fine.dy - 1), let d = score(fine.dx, fine.dy + 1) { sy += subpixel(u, fine.score, d) }
        let area = zncc(a, b, fine.dx, fine.dy, minArea: 0)?.area ?? 0
        return Alignment(dx: sx, dy: sy, score: fine.score,
                         overlap: Double(area) / Double(min(a.width * a.height, b.width * b.height)))
    }

    /// Mean intensities of `a` and `b` over their overlap at the given alignment.
    static func overlapMeans(_ a: GrayImage, _ b: GrayImage, dx: Int, dy: Int) -> (a: Double, b: Double)? {
        let x0 = max(0, dx), x1 = min(a.width, dx + b.width)
        let y0 = max(0, dy), y1 = min(a.height, dy + b.height)
        guard x1 > x0, y1 > y0 else { return nil }
        var sa = 0.0, sb = 0.0
        for y in y0..<y1 {
            for x in x0..<x1 {
                sa += Double(a.pixels[y * a.width + x])
                sb += Double(b.pixels[(y - dy) * b.width + (x - dx)])
            }
        }
        let n = Double((x1 - x0) * (y1 - y0))
        return (sa / n, sb / n)
    }

    // MARK: Internals

    private static func minArea(_ a: GrayImage, _ b: GrayImage, _ fraction: Double) -> Int {
        Int(fraction * Double(min(a.width * a.height, b.width * b.height)))
    }

    private static func subpixel(_ l: Double, _ c: Double, _ r: Double) -> Double {
        let denom = l - 2 * c + r
        guard denom < 0 else { return 0 }
        return max(-0.5, min(0.5, 0.5 * (l - r) / denom))
    }

    private static func coarseCandidates(_ a: GrayImage, _ b: GrayImage, minOverlap: Double) -> [(dx: Int, dy: Int, score: Double)] {
        let minArea = max(4, minArea(a, b, minOverlap))
        var all: [(dx: Int, dy: Int, score: Double)] = []
        for dy in (1 - b.height)..<a.height {
            for dx in (1 - b.width)..<a.width {
                if let s = zncc(a, b, dx, dy, minArea: minArea)?.score { all.append((dx, dy, s)) }
            }
        }
        all.sort { $0.score > $1.score }
        var picked: [(dx: Int, dy: Int, score: Double)] = []
        for c in all where picked.count < 6 {
            if picked.allSatisfy({ abs($0.dx - c.dx) > 2 || abs($0.dy - c.dy) > 2 }) { picked.append(c) }
        }
        return picked
    }

    private static func refine(_ pyramid: [(GrayImage, GrayImage)], from: Int, to: Int, dx: Int, dy: Int,
                               minOverlap: Double) -> (dx: Int, dy: Int, score: Double)? {
        var dx = dx, dy = dy
        var score: Double?
        if from == to {
            let (a, b) = pyramid[from]
            score = zncc(a, b, dx, dy, minArea: minArea(a, b, minOverlap))?.score
        }
        var level = from - 1
        while level >= to {
            let (a, b) = pyramid[level]
            let minArea = minArea(a, b, minOverlap)
            let cx = dx * 2, cy = dy * 2
            var best: (Int, Int, Double)?
            for oy in -2...2 {
                for ox in -2...2 {
                    if let s = zncc(a, b, cx + ox, cy + oy, minArea: minArea)?.score, best == nil || s > best!.2 {
                        best = (cx + ox, cy + oy, s)
                    }
                }
            }
            guard let best else { return nil }
            (dx, dy, score) = (best.0, best.1, best.2)
            level -= 1
        }
        return score.map { (dx, dy, $0) }
    }

    static func zncc(_ a: GrayImage, _ b: GrayImage, _ dx: Int, _ dy: Int, minArea: Int) -> (score: Double, area: Int)? {
        let x0 = max(0, dx), x1 = min(a.width, dx + b.width)
        let y0 = max(0, dy), y1 = min(a.height, dy + b.height)
        let ow = x1 - x0, oh = y1 - y0
        guard ow > 0, oh > 0, ow * oh >= minArea else { return nil }
        var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                for y in y0..<y1 {
                    let ra = y * a.width, rb = (y - dy) * b.width - dx
                    var ra1: Float = 0, rb1: Float = 0, raa: Float = 0, rbb: Float = 0, rab: Float = 0
                    for x in x0..<x1 {
                        let va = pa[ra + x], vb = pb[rb + x]
                        ra1 += va; rb1 += vb
                        raa += va * va; rbb += vb * vb; rab += va * vb
                    }
                    sa += Double(ra1); sb += Double(rb1)
                    saa += Double(raa); sbb += Double(rbb); sab += Double(rab)
                }
            }
        }
        let n = Double(ow * oh)
        let va = n * saa - sa * sa, vb = n * sbb - sb * sb
        guard va > n * n * 1e-2, vb > n * n * 1e-2 else { return nil } // flat (no texture)
        return ((n * sab - sa * sb) / (va * vb).squareRoot(), ow * oh)
    }
}

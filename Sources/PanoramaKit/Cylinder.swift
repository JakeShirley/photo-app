import Foundation

/// Direction the camera was swept in.
public enum PanAxis: Sendable {
    case horizontal, vertical
}

/// Cylindrical projection of a rectilinear image whose optical centre is the image centre.
/// For a horizontal pan the cylinder axis is vertical (and vice versa), so that a pure camera
/// rotation becomes a pure translation between projected frames.
struct CylinderProjection {
    let width: Double
    let height: Double
    /// Focal length in pixels.
    let focal: Double
    let axis: PanAxis

    /// Half extent of the projected image along the pan axis.
    var halfAlong: Double {
        let half = (axis == .horizontal ? width : height) / 2
        return focal * atan(half / focal)
    }

    /// Half extent perpendicular to the pan axis that is covered across the whole image
    /// (the projected edges bow inwards towards the ends).
    var halfAcross: Double {
        let halfAlongSrc = (axis == .horizontal ? width : height) / 2
        let halfAcrossSrc = (axis == .horizontal ? height : width) / 2
        return halfAcrossSrc * focal / (halfAlongSrc * halfAlongSrc + focal * focal).squareRoot()
    }

    /// Maps a projected coordinate along the axis (relative to the centre) to the source
    /// coordinate along the axis and the scale to apply to the across coordinate.
    @inline(__always)
    func unproject(along: Double) -> (along: Double, acrossScale: Double) {
        let s = focal * tan(along / focal)
        return (s, (s * s + focal * focal).squareRoot() / focal)
    }

    /// Projected grayscale image cropped to its fully-covered rectangle.
    func warp(_ image: GrayImage) -> GrayImage {
        let along = max(1, Int((2 * halfAlong).rounded(.down)))
        let across = max(1, Int((2 * halfAcross).rounded(.down)))
        let (w, h) = axis == .horizontal ? (along, across) : (across, along)
        var out = [Float](repeating: 0, count: w * h)
        let cxSrc = Double(image.width) / 2, cySrc = Double(image.height) / 2
        for y in 0..<h {
            for x in 0..<w {
                let px = Double(x) + 0.5 - Double(w) / 2, py = Double(y) + 0.5 - Double(h) / 2
                let sx: Double, sy: Double
                if axis == .horizontal {
                    let u = unproject(along: px)
                    (sx, sy) = (u.along, py * u.acrossScale)
                } else {
                    let u = unproject(along: py)
                    (sx, sy) = (px * u.acrossScale, u.along)
                }
                let fx = min(max(sx + cxSrc - 0.5, 0), Double(image.width - 1))
                let fy = min(max(sy + cySrc - 0.5, 0), Double(image.height - 1))
                out[y * w + x] = image.sample(fx, fy) ?? 0
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }
}

import Foundation
import ImageIO

/// The bits of a photo's metadata that matter for panorama detection and stitching.
public struct PhotoInfo: Equatable, Sendable {
    public var url: URL
    /// Upright pixel dimensions (EXIF orientation applied).
    public var width: Int
    public var height: Int
    public var captureDate: Date?
    public var camera: String?
    /// Lens focal length in mm.
    public var focalLength: Double?
    /// 35mm-equivalent focal length in mm.
    public var focalLength35: Double?

    public init(url: URL, width: Int, height: Int, captureDate: Date? = nil, camera: String? = nil,
                focalLength: Double? = nil, focalLength35: Double? = nil) {
        self.url = url
        self.width = width
        self.height = height
        self.captureDate = captureDate
        self.camera = camera
        self.focalLength = focalLength
        self.focalLength35 = focalLength35
    }

    /// Focal length in pixels at the image's own resolution.
    /// Falls back to a "normal" 50mm-equivalent lens when the EXIF doesn't say.
    public var focalPixels: Double {
        let diagonal = (Double(width * width + height * height)).squareRoot()
        return (focalLength35 ?? 50) * diagonal / 43.2666 // 35mm frame diagonal
    }

    public static func read(_ url: URL) -> PhotoInfo? {
        guard let src = ImageDecoding.source(url),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int,
              var h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) { swap(&w, &h) }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let date = (exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff[kCGImagePropertyTIFFDateTime] as? String)
            .flatMap { timestamp in
                let zone = captureZone(timestamp, exif: exif, gps: props[kCGImagePropertyGPSDictionary] as? [CFString: Any])
                return parseExifDate(timestamp, subsec: exif[kCGImagePropertyExifSubsecTimeOriginal] as? String, timeZone: zone)
            }
        let camera = [tiff[kCGImagePropertyTIFFMake] as? String, tiff[kCGImagePropertyTIFFModel] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        return PhotoInfo(
            url: url, width: w, height: h, captureDate: date,
            camera: camera.isEmpty ? nil : camera,
            focalLength: number(exif[kCGImagePropertyExifFocalLength]),
            focalLength35: number(exif[kCGImagePropertyExifFocalLenIn35mmFilm]).flatMap { $0 > 0 ? $0 : nil }
        )
    }

    private static func number(_ v: Any?) -> Double? {
        (v as? NSNumber)?.doubleValue
    }

    private static func captureZone(_ timestamp: String, exif: [CFString: Any], gps: [CFString: Any]?) -> TimeZone {
        if let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String,
           let zone = TimeZone(identifier: "GMT" + offset) { return zone }
        // Some RAWs omit the offset. GPS is UTC but can lag the shutter by seconds;
        // infer only the time zone so bursts retain their original frame spacing.
        guard let day = gps?[kCGImagePropertyGPSDateStamp] as? String,
              let time = gps?[kCGImagePropertyGPSTimeStamp] as? String,
              let utc = parseExifDate(day + " " + time),
              let local = parseExifDate(timestamp) else { return .current }
        let difference = local.timeIntervalSince(utc)
        let offset = (difference / 900).rounded() * 900
        guard abs(difference - offset) < 60, abs(offset) <= 14 * 3600 else { return .current }
        return TimeZone(secondsFromGMT: Int(offset)) ?? .current
    }

    static func parseExifDate(_ s: String, subsec: String? = nil, timeZone: TimeZone = .gmt) -> Date? {
        // ImageIO includes fractions in GPS timestamps, but EXIF stores them separately.
        let timestamp = s.components(separatedBy: ".")
        let parts = timestamp[0].split(whereSeparator: { $0 == ":" || $0 == " " || $0 == "-" || $0 == "T" }).compactMap { Int($0) }
        guard parts.count >= 6 else { return nil }
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (parts[0], parts[1], parts[2], parts[3], parts[4], parts[5])
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let d = cal.date(from: c) else { return nil }
        let fraction = subsec ?? timestamp.dropFirst().first
        let frac = fraction.flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0
        return d.addingTimeInterval(frac)
    }
}

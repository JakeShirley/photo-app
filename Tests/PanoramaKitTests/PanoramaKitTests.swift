import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PanoramaKit

final class PanoramaKitTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("PanoramaKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    /// A deterministic, richly textured scene.
    private static func scene(width: Int, height: Int, seed: UInt64 = 42) -> CGImage {
        var state = seed
        func rand() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state >> 33) / CGFloat(1 << 31)
        }
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for _ in 0..<(width * height / 2500) {
            ctx.setFillColor(CGColor(red: rand(), green: rand(), blue: rand(), alpha: 1))
            let r = 6 + rand() * 40
            ctx.fillEllipse(in: CGRect(x: rand() * CGFloat(width) - r, y: rand() * CGFloat(height) - r, width: 2 * r, height: r * (0.5 + rand())))
        }
        return ctx.makeImage()!
    }

    /// Writes `image` as a JPEG with the EXIF fields panorama detection relies on.
    @discardableResult
    private func writeJPEG(_ image: CGImage, _ name: String, date: String, subsec: String = "00", focal35: Int = 1000) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: date,
                kCGImagePropertyExifSubsecTimeOriginal: subsec,
                kCGImagePropertyExifFocalLength: 50.0,
                kCGImagePropertyExifFocalLenIn35mmFilm: focal35,
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test", kCGImagePropertyTIFFModel: "Cam"],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private static func gray(_ image: CGImage) -> GrayImage { GrayImage(image)! }

    // MARK: Registration

    func testRegistrationRecoversTranslation() throws {
        let scene = Self.scene(width: 1400, height: 700)
        let a = Self.gray(scene.cropping(to: CGRect(x: 100, y: 50, width: 800, height: 600))!)
        let b = Self.gray(scene.cropping(to: CGRect(x: 610, y: 43, width: 800, height: 600))!)
        let r = try XCTUnwrap(Registration.align(a, b))
        XCTAssertEqual(r.dx, 510, accuracy: 0.6)
        XCTAssertEqual(r.dy, -7, accuracy: 0.6)
        XCTAssertGreaterThan(r.score, 0.9)
    }

    func testRegistrationRejectsUnrelatedImages() {
        let a = Self.gray(Self.scene(width: 400, height: 300, seed: 1))
        let b = Self.gray(Self.scene(width: 400, height: 300, seed: 2))
        let r = Registration.align(a, b)
        XCTAssertLessThan(r?.score ?? 0, 0.5)
    }

    // MARK: Detection

    func testFractionalGPSTimeInfersZoneWithoutReplacingShutterTime() throws {
        let url = dir.appendingPathComponent("gps.jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:06:01 16:15:17",
                kCGImagePropertyExifSubsecTimeOriginal: "25",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSDateStamp: "2026:06:01",
                kCGImagePropertyGPSTimeStamp: "10:30:15.50",
            ],
        ]
        CGImageDestinationAddImage(dest, Self.scene(width: 32, height: 32), props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let expected = try XCTUnwrap(PhotoInfo.parseExifDate("2026:06:01 10:30:17", subsec: "25"))
        XCTAssertEqual(PhotoInfo.read(url)?.captureDate, expected)
    }

    func testSequencesSplitOnTimeGapsCameraAndBursts() {
        func info(_ name: String, _ t: TimeInterval, camera: String = "Cam", width: Int = 800) -> PhotoInfo {
            PhotoInfo(url: URL(fileURLWithPath: "/x/\(name)"), width: width, height: 600,
                      captureDate: Date(timeIntervalSince1970: t), camera: camera, focalLength: 24)
        }
        let runs = PanoramaDetector.sequences([
            info("a", 0), info("b", 2), info("c", 4),       // sweep
            info("a.arw", 0), info("b.arw", 2),             // RAW+JPEG: its own sweep
            info("d", 100), info("e", 100.1),               // burst: too fast
            info("f", 200), info("g", 202, camera: "Other"), // different camera
            info("h", 300), info("i", 302, width: 900),     // different size
            PhotoInfo(url: URL(fileURLWithPath: "/x/j"), width: 800, height: 600), // no date
        ])
        XCTAssertEqual(Set(runs.map { $0.map(\.url.lastPathComponent) }), [["a", "b", "c"], ["a.arw", "b.arw"]])
    }

    func testDetectFindsSweepAndIgnoresOthers() throws {
        let scene = Self.scene(width: 2400, height: 700)
        for (i, x) in [0, 520, 1040, 1560].enumerated() {
            try writeJPEG(scene.cropping(to: CGRect(x: x, y: 40 + i * 5, width: 800, height: 600))!,
                          "IMG_\(i + 1).jpg", date: "2026:06:01 10:00:0\(2 * i)")
        }
        // Same scene again, barely moved: a near-duplicate, not a panorama.
        try writeJPEG(scene.cropping(to: CGRect(x: 1580, y: 50, width: 800, height: 600))!, "IMG_5.jpg", date: "2026:06:01 10:00:09")
        // A different scene shortly after.
        try writeJPEG(Self.scene(width: 800, height: 600, seed: 7), "IMG_6.jpg", date: "2026:06:01 10:00:11")

        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let groups = PanoramaDetector().detect(urls)
        XCTAssertEqual(groups.map { $0.map(\.lastPathComponent) }, [["IMG_1.jpg", "IMG_2.jpg", "IMG_3.jpg", "IMG_4.jpg"]])
    }

    // MARK: Stitching

    func testStitchReconstructsScene() throws {
        let scene = Self.scene(width: 2400, height: 700)
        let offsets = [(0, 40), (520, 48), (1040, 36), (1560, 44)]
        // Out of order on purpose, sweeping right-to-left.
        var urls: [URL] = []
        for (i, (x, y)) in offsets.reversed().enumerated() {
            urls.append(try writeJPEG(scene.cropping(to: CGRect(x: x, y: y, width: 800, height: 600))!,
                                      "P\(i).jpg", date: "2026:06:01 10:00:0\(i)"))
        }
        let result = try PanoramaStitcher().stitch(urls)
        XCTAssertEqual(result.axis, .horizontal)
        // Long focal length ≈ planar, so the output should be the union width and the common height.
        XCTAssertEqual(Double(result.image.width), 2360, accuracy: 4)
        XCTAssertEqual(Double(result.image.height), 588, accuracy: 4)

        // Compare against the matching region of the scene (common rows are y 48…636).
        let out = Self.gray(result.image)
        let truth = Self.gray(scene.cropping(to: CGRect(x: 0, y: 48, width: result.image.width, height: result.image.height))!)
        var err = 0.0
        for i in 0..<out.pixels.count { err += Double(abs(out.pixels[i] - truth.pixels[i])) }
        XCTAssertLessThan(err / Double(out.pixels.count), 6, "mean absolute error vs. original scene")
    }

    /// Frames rendered by actually rotating a pinhole camera inside a cylindrical scene must stitch
    /// back into that scene (checks the cylindrical projection, not just translation).
    func testStitchUndoesCameraRotation() throws {
        let cylinder = Self.gray(Self.scene(width: 2600, height: 800, seed: 9))
        let focal35 = 30.0, w = 800, h = 600
        let f = focal35 * 1000 / 43.2666 // focal length in px for an 800×600 frame
        var urls: [URL] = []
        for i in 0..<4 {
            let yawOffset = 300 + Double(i) * 500 // frame centre position on the unrolled cylinder
            var bytes = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let px = Double(x) + 0.5 - Double(w) / 2, py = Double(y) + 0.5 - Double(h) / 2
                    let along = f * atan(px / f) + yawOffset
                    let across = py * f / (px * px + f * f).squareRoot() + 400
                    bytes[y * w + x] = UInt8(cylinder.sample(along - 0.5, across - 0.5) ?? 0)
                }
            }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            urls.append(try writeJPEG(img, "R\(i).jpg", date: "2026:06:01 10:00:0\(i)", focal35: Int(focal35)))
        }
        let result = try PanoramaStitcher().stitch(urls)
        let halfAlong = f * atan(400 / f), halfAcross = 300 * f / (400 * 400 + f * f).squareRoot()
        XCTAssertEqual(Double(result.image.width), 1500 + 2 * halfAlong, accuracy: 4)
        XCTAssertEqual(Double(result.image.height), 2 * halfAcross, accuracy: 4)

        let out = Self.gray(result.image)
        let x0 = 300 - halfAlong, y0 = 400 - halfAcross
        var err = 0.0, n = 0
        for y in stride(from: 4, to: out.height - 4, by: 1) {
            for x in stride(from: 4, to: out.width - 4, by: 1) {
                guard let t = cylinder.sample(Double(x) + x0, Double(y) + y0) else { continue }
                err += Double(abs(out.pixels[y * out.width + x] - t)); n += 1
            }
        }
        XCTAssertLessThan(err / Double(n), 8, "mean absolute error vs. cylindrical scene")
    }

    func testStitchRefusesNonOverlappingPhotos() throws {
        let a = try writeJPEG(Self.scene(width: 800, height: 600, seed: 1), "A.jpg", date: "2026:06:01 10:00:00")
        let b = try writeJPEG(Self.scene(width: 800, height: 600, seed: 2), "B.jpg", date: "2026:06:01 10:00:02")
        XCTAssertThrowsError(try PanoramaStitcher().stitch([a, b])) { error in
            XCTAssertEqual(error as? PanoramaError, .noOverlap(a, b))
        }
    }

    func testWriteKeepsCaptureMetadata() throws {
        let src = try writeJPEG(Self.scene(width: 200, height: 100), "S.jpg", date: "2026:06:01 10:00:00")
        let out = dir.appendingPathComponent("out.jpg")
        try PanoramaStitcher.write(Self.scene(width: 300, height: 100), to: out, metadataFrom: src)
        let info = try XCTUnwrap(PhotoInfo.read(out))
        XCTAssertEqual(info.width, 300)
        XCTAssertEqual(info.captureDate, PhotoInfo.read(src)?.captureDate)
        XCTAssertEqual(info.camera, "Test Cam")
    }
}

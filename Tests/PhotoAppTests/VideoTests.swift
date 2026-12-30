import AVKit
import ImageIO
import XCTest
@testable import PhotoApp

final class VideoTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func settle(_ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
    }

    func testScanUsesNaturalNamesForTiesAndWaitsForCopies() async throws {
        for name in ["clip10.MP4", "clip2.jpg", "clip1.Mov", "clip1.XML"] {
            let url = folder.appendingPathComponent(name)
            try Data([1]).write(to: url)
            try settle(url)
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested.mov"), withIntermediateDirectories: false)
        try Data().write(to: folder.appendingPathComponent("copy.m4v"))

        let result = await PhotoScanner.scan(.folder(folder))
        XCTAssertTrue(result.unsettled)
        XCTAssertEqual(result.photos.map(\.lastPathComponent), ["clip1.Mov", "clip2.jpg", "clip10.MP4"])
        XCTAssertEqual(result.photos.filter(PhotoScanner.isPhoto).map(\.lastPathComponent), ["clip2.jpg"])
    }

    @MainActor
    func testVideoPlaybackAndPhotoNavigation() async throws {
        _ = NSApplication.shared
        let url = folder.appendingPathComponent("clip.mp4")
        try await writePortraitVideo(url, fps: 120)
        try settle(url)
        let poster = try XCTUnwrap(ImageLoader.decodeThumbnail(url, maxPixels: 32))
        XCTAssertEqual(poster.width, 16)
        XCTAssertEqual(poster.height, 32)
        let asset = AVURLAsset(url: url)
        let creation = try await asset.load(.creationDate)?.load(.dateValue)
        let date = try XCTUnwrap(creation)
        try writePhoto(poster, name: "DSC001.jpg", date: date.addingTimeInterval(-60))
        try writePhoto(poster, name: "DSC002.jpg", date: date.addingTimeInterval(60))
        let regular = folder.appendingPathComponent("regular.mp4")
        try await writePortraitVideo(regular, fps: 60)
        try settle(regular)

        let model = PhotoModel()
        let loaded = expectation(description: "Folder loaded")
        model.onReload = { loaded.fulfill() }
        model.load(.folder(folder))
        await fulfillment(of: [loaded], timeout: 5)
        XCTAssertEqual(model.photos.map(\.lastPathComponent), ["DSC001.jpg", "clip.mp4", "regular.mp4", "DSC002.jpg"])

        let viewer = ViewerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        viewer.model = model
        viewer.show(1)
        let playerView = try XCTUnwrap(viewer.subviews.compactMap { $0 as? AVPlayerView }.first)
        let player = try XCTUnwrap(playerView.player)
        XCTAssertEqual(playerView.controlsStyle, .inline)
        let menu = try XCTUnwrap(playerView.actionPopUpButtonMenu)
        let edit = try XCTUnwrap(menu.item(withTitle: "Edit Slo-mo…"))
        XCTAssertEqual(player.rate, 1)
        let middle = expectation(description: "Entered slow motion")
        let outro = expectation(description: "Returned to real time")
        let observer = player.addBoundaryTimeObserver(forTimes: [0.2, 0.45].map {
            NSValue(time: CMTime(seconds: $0, preferredTimescale: 600))
        }, queue: .main) {
            if player.currentTime().seconds < 0.4 {
                middle.fulfill()
            } else {
                XCTAssertEqual(player.rate, 1)
                outro.fulfill()
            }
        }
        defer { player.removeTimeObserver(observer) }
        await fulfillment(of: [middle], timeout: 5)
        XCTAssertEqual(player.rate, 0.25)
        let toggle = try XCTUnwrap(menu.item(withTitle: "Play Slo-mo"))
        menu.performActionForItem(at: menu.index(of: toggle))
        XCTAssertEqual(player.rate, 1)
        menu.performActionForItem(at: menu.index(of: toggle))
        XCTAssertEqual(player.rate, 0.25)

        let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                                  isARepeat: false, keyCode: 49))
        viewer.keyDown(with: space)
        XCTAssertEqual(player.timeControlStatus, .paused)
        viewer.show(1)
        XCTAssertEqual(player.timeControlStatus, .paused)
        viewer.keyDown(with: space)
        XCTAssertEqual(player.rate, 0.25)
        await fulfillment(of: [outro], timeout: 5)
        menu.performActionForItem(at: menu.index(of: edit))
        XCTAssertEqual(playerView.controlsStyle, .none)
        viewer.next()
        XCTAssertEqual(playerView.controlsStyle, .inline)
        XCTAssertNil(playerView.actionPopUpButtonMenu)
        viewer.next()
        XCTAssertEqual(viewer.currentURL?.lastPathComponent, "DSC002.jpg")
        XCTAssertEqual(player.rate, 0)
        XCTAssertNil(player.currentItem)
        viewer.show(1)
        XCTAssertEqual(playerView.controlsStyle, .inline)
        XCTAssertNotNil(playerView.actionPopUpButtonMenu)
        let reopened = try XCTUnwrap(playerView.player)
        viewer.isHidden = true
        XCTAssertEqual(reopened.rate, 0)
        XCTAssertNil(reopened.currentItem)
    }

    func testFavoritesKeepCaptureOrderAndVideoTimingAcrossFolders() async throws {
        let other = folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let clip = other.appendingPathComponent("Z.mp4")
        try await writePortraitVideo(clip, fps: 120)
        let poster = try XCTUnwrap(ImageLoader.decodeThumbnail(clip, maxPixels: 32))
        let creation = try await AVURLAsset(url: clip).load(.creationDate)?.load(.dateValue)
        try writePhoto(poster, name: "A.jpg", date: try XCTUnwrap(creation).addingTimeInterval(60))
        let photo = folder.appendingPathComponent("A.jpg")
        let missing = folder.appendingPathComponent("unavailable.mov")

        let result = await PhotoScanner.scan(.favorites, favorites: [photo.path, missing.path, clip.path])
        XCTAssertEqual(result.photos, [clip, photo])
        XCTAssertEqual(result.media[clip]?.playbackRate, 0.25)
    }

    @MainActor
    func testDraggingSlowMotionMarkersWhilePaused() async throws {
        _ = NSApplication.shared
        let url = folder.appendingPathComponent("clip.mp4")
        try await writePortraitVideo(url, fps: 120)
        let player = AVPlayer(url: url)
        let item = try XCTUnwrap(player.currentItem)
        let ready = keyValueObservingExpectation(for: item, keyPath: "status", expectedValue: AVPlayerItem.Status.readyToPlay.rawValue)
        await fulfillment(of: [ready], timeout: 5)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 52), styleMask: .borderless, backing: .buffered, defer: true)
        let playerView = AVPlayerView()
        playerView.player = player
        let editor = SlowMotionEditor()
        let bar = editor.timeline
        window.contentView = editor.view
        editor.attach(to: playerView, url: url, rate: 0.25)
        XCTAssertTrue(editor.view.isHidden)
        editor.beginEditing()
        XCTAssertFalse(editor.view.isHidden)
        XCTAssertEqual(playerView.controlsStyle, .none)
        editor.view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(bar.track.width, 150)
        func mouse(_ type: NSEvent.EventType, at fraction: Double, y: CGFloat? = nil) throws -> NSEvent {
            let point = NSPoint(x: bar.track.minX + fraction * bar.track.width, y: y ?? bar.track.midY)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: bar.convert(point, to: nil), modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let original = bar.range
        let seek = expectation(forNotification: AVPlayerItem.timeJumpedNotification, object: item)
        bar.mouseDown(with: try mouse(.leftMouseDown, at: 0.5))
        bar.mouseUp(with: try mouse(.leftMouseUp, at: 0.5))
        await fulfillment(of: [seek], timeout: 5)
        XCTAssertEqual(player.currentTime().seconds, item.duration.seconds / 2, accuracy: 0.01)
        XCTAssertEqual(bar.range, original)
        for (start, end) in [(0.2, 0.35), (0.8, 0.65)] {
            bar.mouseDown(with: try mouse(.leftMouseDown, at: start, y: bar.bounds.midY - 12))
            bar.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
            bar.mouseUp(with: try mouse(.leftMouseUp, at: end))
        }
        XCTAssertEqual(bar.range.lowerBound, 0.35, accuracy: 0.005)
        XCTAssertEqual(bar.range.upperBound, 0.65, accuracy: 0.005)
        XCTAssertEqual(player.rate, 0)
        let adjusted = bar.range
        editor.finishEditing()
        XCTAssertTrue(editor.view.isHidden)
        XCTAssertEqual(playerView.controlsStyle, .inline)
        editor.attach(to: playerView, url: folder.appendingPathComponent("other.mp4"), rate: 0.25)
        XCTAssertNotEqual(bar.range, adjusted)
        editor.attach(to: playerView, url: url, rate: 0.25)
        editor.beginEditing()
        XCTAssertEqual(bar.range, adjusted)
        bar.range = original
        editor.cancelEditing()
        XCTAssertEqual(bar.range, adjusted)
        XCTAssertTrue(editor.view.isHidden)
        XCTAssertEqual(playerView.controlsStyle, .inline)
        XCTAssertEqual(player.rate, 0)
        editor.detach()
    }

    @MainActor
    func testSloMoHandlesAreKeyboardAndAccessibilityAdjustable() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 36), styleMask: .borderless, backing: .buffered, defer: true)
        let bar = SlowMotionTimeline(frame: window.contentLayoutRect)
        window.contentView = bar
        bar.layoutSubtreeIfNeeded()
        var seek: Double?
        bar.onSeek = { seek = $0 }
        let right = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{f703}",
                                                  charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124))
        bar.moveFocus(backwards: false)
        let start = try XCTUnwrap(window.firstResponder as? NSView)
        XCTAssertEqual(start.accessibilityRole(), .slider)
        XCTAssertEqual(start.accessibilityLabel(), "Slo-mo start")
        start.keyDown(with: right)
        XCTAssertEqual(bar.range.lowerBound, 0.21, accuracy: 0.0001)
        XCTAssertEqual(seek, bar.range.lowerBound)
        bar.moveFocus(backwards: false)
        let end = try XCTUnwrap(window.firstResponder as? NSView)
        XCTAssertEqual(end.accessibilityLabel(), "Slo-mo end")
        XCTAssertTrue(end.accessibilityPerformDecrement())
        XCTAssertEqual(bar.range.upperBound, 0.79, accuracy: 0.0001)
        XCTAssertEqual(seek, bar.range.upperBound)
        bar.moveFocus(backwards: false)
        let playhead = try XCTUnwrap(window.firstResponder as? NSView)
        XCTAssertEqual(playhead.accessibilityLabel(), "Playhead")
        XCTAssertTrue(playhead.accessibilityPerformIncrement())
        XCTAssertEqual(try XCTUnwrap(seek), 0.80, accuracy: 0.0001)
        XCTAssertEqual(playhead.accessibilityValue() as? Double, 80)
        bar.moveFocus(backwards: true)
        XCTAssertTrue(window.firstResponder === end)
    }

    func testSixtyFPSIsNotSlowedAgain() async throws {
        let url = folder.appendingPathComponent("conformed.mp4")
        try await writePortraitVideo(url, fps: 60)
        let movie = await MediaInfo.movie(url, fallbackDate: .distantPast)
        XCTAssertEqual(movie.playbackRate, 1)
    }

    func testRefreshReusesOnlyUnchangedMovieMetadata() async throws {
        let url = folder.appendingPathComponent("clip.mp4")
        try await writePortraitVideo(url, fps: 120)
        try settle(url)
        let first = await PhotoScanner.scan(.folder(folder))
        let scannedURL = try XCTUnwrap(first.photos.first)
        let cached = try XCTUnwrap(first.media[scannedURL])
        XCTAssertEqual(cached.playbackRate, 0.25)
        let stamp = try XCTUnwrap(cached.movieModificationDate)
        let previous = [scannedURL: MediaInfo(date: .distantPast, playbackRate: 0.125, movieModificationDate: stamp)]
        let unchanged = await PhotoScanner.scan(.folder(folder), previous: previous)
        XCTAssertEqual(unchanged.media[scannedURL]?.playbackRate, 0.125)
        try FileManager.default.setAttributes([.modificationDate: stamp.addingTimeInterval(10)], ofItemAtPath: url.path)
        let changed = await PhotoScanner.scan(.folder(folder), previous: unchanged.media)
        XCTAssertEqual(changed.media[scannedURL]?.playbackRate, 0.25)
    }

    private func writePhoto(_ image: CGImage, name: String, date: Date) throws {
        let url = folder.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 7200)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let exif = [kCGImagePropertyExifDateTimeOriginal: formatter.string(from: date),
                    kCGImagePropertyExifOffsetTimeOriginal: "+02:00"]
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try settle(url)
    }

    // A silent clip with camera-style orientation metadata, without a binary fixture.
    private func writePortraitVideo(_ url: URL, fps: Int32) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 64,
        ])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 128, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = try XCTUnwrap(buffer)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<60 {
            let timeout = Date(timeIntervalSinceNow: 5)
            while !input.isReadyForMoreMediaData && writer.status == .writing && Date() < timeout {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard input.isReadyForMoreMediaData else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}

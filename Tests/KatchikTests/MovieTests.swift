import AVFoundation
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Katchik

final class MovieTests: XCTestCase {
    @MainActor func testPreferencesPersistWithoutChangingPhotoShortcuts() async throws {
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let photoKey = CaptureAction.annotate.preferenceKey
        let photoShortcut = try JSONEncoder().encode(Shortcut(key: 19, modifiers: 256))
        defaults.set(photoShortcut, forKey: photoKey)

        let preferences = MoviePreferences(defaults: defaults)
        XCTAssertEqual(preferences.value, MovieSettings())
        XCTAssertFalse(preferences.value.systemAudio)
        XCTAssertEqual(preferences.value.microphone, .off)
        try await MoviePreferences.prepareMicrophone(.off)

        preferences.value.fps = 60
        preferences.value.resolution = .uhd
        preferences.value.systemAudio = true
        preferences.value.microphone = .device("test-usb")
        preferences.value.cursor = false
        if preferences.codecs.contains(.hevc) { preferences.value.codec = .hevc }
        if preferences.containers.contains(.mov) { preferences.value.container = .mov }
        XCTAssertEqual(MoviePreferences(defaults: defaults).value, preferences.value)
        XCTAssertEqual(defaults.data(forKey: photoKey), photoShortcut)
        preferences.value.fps = 0
        XCTAssertEqual(MoviePreferences(defaults: defaults).value.fps, 30)
    }

    func testRegionOnSecondaryRetinaDisplayAndNativeAudioChoices() throws {
        let left = CaptureDisplay(id: 2, frame: CGRect(x: -1600, y: 120, width: 1600, height: 1000), scale: 2)
        let main = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
        let displays = [main, left]
        let rect = CGRect(x: -1580, y: 270, width: 1440, height: 810)
        let region = try MovieRegion(rect: rect, displays: displays, resolution: .fullHD)
        XCTAssertEqual(region.display, left)
        XCTAssertEqual(region.sourceRect, CGRect(x: 20, y: 40, width: 1440, height: 810))
        XCTAssertEqual(region.dimensions, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(MovieResolution.hd.fit(CGSize(width: 1080, height: 1920)), CGSize(width: 720, height: 1280))
        XCTAssertEqual(MovieResolution.uhd.fit(CGSize(width: 501, height: 317)), CGSize(width: 500, height: 316))
        XCTAssertThrowsError(try MovieRegion(rect: CGRect(x: -50, y: 200, width: 100, height: 50),
                                              displays: displays, resolution: .hd))
        XCTAssertThrowsError(try MovieRegion(rect: CGRect(x: -51, y: 200, width: 1, height: 50),
                                              displays: displays, resolution: .hd))

        if #available(macOS 15, *) {
            for microphone in [MovieMicrophone.off, .systemDefault, .device("test-usb")] {
                for systemAudio in [false, true] {
                    var settings = MovieSettings()
                    settings.fps = 50
                    settings.systemAudio = systemAudio
                    settings.microphone = microphone
                    settings.cursor = false
                    let config = region.configuration(for: settings)
                    XCTAssertEqual(config.sourceRect, region.sourceRect)
                    XCTAssertEqual(config.width, 1920)
                    XCTAssertEqual(config.height, 1080)
                    XCTAssertEqual(config.minimumFrameInterval, CMTime(value: 1, timescale: 50))
                    XCTAssertEqual(config.capturesAudio, systemAudio)
                    XCTAssertEqual(config.captureMicrophone, microphone != .off)
                    XCTAssertEqual(config.microphoneCaptureDeviceID, microphone == .device("test-usb") ? "test-usb" : nil)
                    XCTAssertFalse(config.showsCursor)
                }
            }
        }
        XCTAssertEqual(movieTime(61.9), "1:01")
        XCTAssertEqual(movieTime(3661.9), "1:01:01")
        XCTAssertEqual(movieTime(.infinity), "0:00")
    }

    func testSavingPreservesCollisionsAndRecoversInterruptedTakes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let now = Date()
        func destination() throws -> MovieDestination { try MovieDestination(in: root, container: .mp4, date: now) }
        let first = try destination()
        let second = try destination()
        try Data([1]).write(to: first.partial)
        try Data([2]).write(to: second.partial)
        XCTAssertTrue(try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).isEmpty)
        let a = try first.publish()
        let b = try second.publish()
        XCTAssertNotEqual(a.lastPathComponent, b.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: a), Data([1]))
        XCTAssertEqual(try Data(contentsOf: b), Data([2]))

        let empty = try destination()
        try Data().write(to: empty.partial)
        XCTAssertThrowsError(try empty.publish())
        _ = empty.recover(after: MovieError.empty)
        XCTAssertFalse(fm.fileExists(atPath: empty.partial.deletingLastPathComponent().path))
        let interrupted = try destination()
        try Data([3]).write(to: interrupted.partial)
        _ = interrupted.recover(after: MovieError.finalization)
        let all = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertEqual(all.count, 3)
        let recovered = try XCTUnwrap(all.first { $0.lastPathComponent.contains("interrompue") })
        XCTAssertEqual(try Data(contentsOf: recovered), Data([3]))
    }

    @MainActor func testVideoInGalleryAfterRelaunchAndMixedFilmstrip() async throws {
        let fm = FileManager.default
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("Mire.mp4")
        try await Self.writeTestMovie(at: url)
        let library = root.appendingPathComponent("Historique")
        let history = CaptureHistory(directory: library, defaults: defaults)
        let record = try await history.archiveMovie(at: url, date: Date())
        let movie = try XCTUnwrap(record.movie)
        XCTAssertEqual([record.width, record.height], [96, 64])
        XCTAssertEqual(movie.duration, 1, accuracy: 0.06)
        XCTAssertEqual(try movie.fileURL().resolvingSymlinksInPath().path, url.resolvingSymlinksInPath().path)
        let poster = try await history.thumbnail(for: record)
        XCTAssertEqual([poster.width, poster.height], [96, 64])
        let photo = CaptureRecord(image: poster, date: Date(timeIntervalSince1970: 0))
        try await history.archive(photo, document: ImageDocument(poster))
        let trash = root.appendingPathComponent("Corbeille")
        try fm.createDirectory(at: trash, withIntermediateDirectories: false)
        let reloaded = CaptureHistory(directory: library, defaults: defaults, trashItem: { url in
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        })
        try reloaded.load()
        XCTAssertEqual(reloaded.entries, [record, photo])
        XCTAssertEqual(reloaded.recent(including: photo), [record, photo])
        XCTAssertThrowsError(try reloaded.document(for: record))
        let stored = library.appendingPathComponent(record.id)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: stored.path)), ["preview.png", "capture.json"])
        let moved = root.appendingPathComponent("Mire déplacée.mp4")
        try fm.moveItem(at: url, to: moved)
        XCTAssertEqual(try reloaded.fileURL(for: record).resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var gallery: HistoryWindow?
        let delegate = AppDelegate(defaults: defaults, pasteboard: board, history: reloaded, downloads: { root },
                                   present: { gallery = $0 as? HistoryWindow })
        delegate.showHistory()
        let galleryView = try XCTUnwrap(gallery?.window?.contentView as? NSHostingView<HistoryGallery>)
        galleryView.rootView.togglePin(record)
        let pinned = CaptureHistory(directory: library, defaults: defaults)
        try pinned.load()
        XCTAssertEqual(pinned.entries.filter(\.isPinned).map(\.id), [record.id])
        galleryView.rootView.copy(record)
        let pasted = try XCTUnwrap((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first)
        XCTAssertEqual(pasted.resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path)
        let bytes = try Data(contentsOf: moved)
        galleryView.rootView.remove(record)
        XCTAssertTrue(fm.fileExists(atPath: moved.path))
        try await answerTrashConfirmation(in: try XCTUnwrap(gallery?.window), button: "Placer dans la corbeille",
                                         expectedDetail: moved.lastPathComponent)
        XCTAssertFalse(fm.fileExists(atPath: moved.path))
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent(moved.lastPathComponent)), bytes)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: trash.path)), [moved.lastPathComponent, record.id])
        XCTAssertEqual(reloaded.entries, [photo])
    }

    @MainActor func testHistoryLimitTrashesReviewedAndAutomaticallyExpiredMovieFiles() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let trash = root.appendingPathComponent("Corbeille")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("Historique")
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = CaptureHistory(directory: library, defaults: defaults, trashItem: { url in
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        })
        let source = root.appendingPathComponent("Original.mp4")
        try await Self.writeTestMovie(at: source)
        let bytes = try Data(contentsOf: source)
        let image = try XCTUnwrap(imageContext(width: 8, height: 8, colorSpace: nil).makeImage())
        let doc = ImageDocument(image)
        func addPhoto(at seconds: Double) async throws -> CaptureRecord {
            let photo = CaptureRecord(image: image, date: Date(timeIntervalSince1970: seconds))
            try await history.archive(photo, document: doc)
            return photo
        }
        let oldest = try await addPhoto(at: 1)
        let movie = try await history.archiveMovie(at: source, date: Date(timeIntervalSince1970: 2))
        _ = try await addPhoto(at: 3)
        try history.togglePin(for: oldest)

        let reviewed = try history.planLimit(1)
        XCTAssertEqual(reviewed.removals.map(\.id), [oldest.id, movie.id])
        XCTAssertEqual(reviewed.photoCount, 1)
        XCTAssertEqual(reviewed.videoCount, 1)
        XCTAssertEqual(reviewed.pinnedCount, 1)
        XCTAssertEqual(history.entries.count, 3)
        XCTAssertEqual(history.maximum, 200)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)

        let latest = try await addPhoto(at: 4)
        XCTAssertFalse(try history.applyLimit(reviewed))
        XCTAssertEqual(history.entries.count, 4)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)
        let fresh = try history.planLimit(1)
        XCTAssertEqual(fresh.photoCount, 2)
        XCTAssertEqual(fresh.videoCount, 1)
        XCTAssertTrue(try history.applyLimit(fresh))
        XCTAssertEqual(history.entries, [latest])
        XCTAssertEqual(CaptureHistory(directory: library, defaults: defaults).maximum, 1)
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent(source.lastPathComponent)), bytes)

        let second = root.appendingPathComponent("Suivante.mp4")
        try bytes.write(to: second)
        let last = try await history.archiveMovie(at: second, date: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(history.entries, [last])
        XCTAssertTrue(fm.fileExists(atPath: second.path))
        let newest = try await addPhoto(at: 6)
        XCTAssertEqual(history.entries, [newest])
        XCTAssertFalse(fm.fileExists(atPath: second.path))
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent(second.lastPathComponent)), bytes)
    }

    @MainActor func testMovieTrashCanRetryAndNeverTakesAReplacementAtTheSamePath() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let trash = root.appendingPathComponent("Corbeille")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Prise.mp4")
        try await Self.writeTestMovie(at: source)
        let bytes = try Data(contentsOf: source)
        var failOn: String?
        let history = CaptureHistory(directory: root.appendingPathComponent("Historique"), trashItem: { url in
            if url.lastPathComponent == failOn { throw CocoaError(.fileWriteNoPermission) }
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        })
        let record = try await history.archiveMovie(at: source, date: Date())
        for name in [source.lastPathComponent, record.id] {
            failOn = name
            XCTAssertThrowsError(try history.moveToTrash(record))
            XCTAssertEqual(history.entries, [record])
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)
        }
        failOn = nil
        let legacyBookmark = try source.bookmarkData(options: .minimalBookmark)
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record.movie)) as? [String: Any])
        legacyJSON["bookmark"] = legacyBookmark.base64EncodedString()
        let legacy = try JSONDecoder().decode(MovieReference.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        let moved = root.appendingPathComponent("Déplacée.mp4")
        try fm.moveItem(at: source, to: moved)
        XCTAssertEqual(try legacy.fileURL().resolvingSymlinksInPath(), moved.resolvingSymlinksInPath())
        try Data([42]).write(to: source)
        // A bookmark may resolve to the original by ID, or report a stale path on this volume.
        if let legacyURL = try? legacy.fileURL() { XCTAssertEqual(try Data(contentsOf: legacyURL), bytes) }
        try? history.moveToTrash(record)
        XCTAssertEqual(try Data(contentsOf: source), Data([42]))
        if !history.entries.isEmpty {
            try fm.removeItem(at: moved)
            try fm.removeItem(at: source)
            try history.moveToTrash(record)
        }
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: trash.appendingPathComponent(record.id).path))
    }

    // Generate the input media without reading a display, microphone, or sound output.
    private static func writeTestMovie(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 96, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MovieError.empty }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<4 {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, 96, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            XCTAssertEqual(status, kCVReturnSuccess)
            let pixelBuffer = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            let length = CVPixelBufferGetBytesPerRow(pixelBuffer) * CVPixelBufferGetHeight(pixelBuffer)
            memset(CVPixelBufferGetBaseAddress(pixelBuffer), 50 + Int32(frame) * 40, length)
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            for _ in 0..<100 where !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard input.isReadyForMoreMediaData,
                  adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 4))
            else { throw writer.error ?? MovieError.empty }
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MovieError.empty }
    }
}

extension MovieTests {
    @MainActor private func waitForPlayback(_ model: MoviePlayback) async throws {
        for _ in 0..<150 where !model.ready { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(model.ready, model.message ?? "Vidéo non chargée")
        await model.loadTiming()
    }

    @MainActor func testWideCutThumbnailsLeaveControlsAboveAndBelowClickable() throws {
        _ = NSApplication.shared
        let context = try imageContext(width: 108, height: 62, colorSpace: nil)
        let thumbnail = try XCTUnwrap(context.makeImage())
        let modes = Picker("Découpe", selection: .constant(MovieCutMode.keep)) {
            ForEach(MovieCutMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
        let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 8) {
            modes
            MovieCutThumbnails(frames: Array(repeating: thumbnail, count: 8))
            modes
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1728, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        func segments(in view: NSView) -> [NSSegmentedControl] {
            if let control = view as? NSSegmentedControl { return [control] }
            return view.subviews.flatMap(segments)
        }
        let controls = segments(in: host)
        XCTAssertEqual(controls.count, 2)
        for control in controls {
            for fraction: CGFloat in [0.25, 0.75] {
                let center = NSPoint(x: control.bounds.width * fraction, y: control.bounds.midY)
                let hit = try XCTUnwrap(host.hitTest(control.convert(center, to: host.superview)))
                XCTAssertTrue(hit === control || hit.isDescendant(of: control))
            }
        }
    }

    func testKeptRangesForExtractAndMiddleCut() throws {
        let duration = CMTime(value: 10, timescale: 1)
        let frame = 1.0 / 30
        var cut = MovieCut(start: 2, end: 6)
        var ranges = try cut.ranges(in: duration, frame: frame)
        XCTAssertEqual(ranges.map { $0.start.seconds }, [2])
        XCTAssertEqual(ranges.map { $0.duration.seconds }, [4])
        cut.mode = .remove
        ranges = try cut.ranges(in: duration, frame: frame)
        XCTAssertEqual(ranges.map { $0.start.seconds }, [0, 6])
        XCTAssertEqual(ranges.map { $0.duration.seconds }, [2, 4])
        cut.start = 0
        XCTAssertEqual(try cut.ranges(in: duration, frame: frame).map { $0.duration.seconds }, [4])
        cut.end = 10
        XCTAssertThrowsError(try cut.ranges(in: duration, frame: frame))
        cut.start = 2
        XCTAssertEqual(try cut.ranges(in: duration, frame: frame).map { $0.duration.seconds }, [2])
        cut.start = 11
        XCTAssertThrowsError(try cut.ranges(in: duration, frame: frame))
        XCTAssertFalse(MovieCut(start: .nan, end: 1).isValid(duration: 2, frame: frame))
        XCTAssertFalse(MovieCut(start: 1, end: 1.001).isValid(duration: 2, frame: frame))
        XCTAssertEqual(movieEditTime(59.998), "1:00,00")
    }

    func testSeekingAfterMiddleCutReturnsTheKeptFrames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Original.mp4")
        try await Self.writeTestMovie(at: source)
        let cut = MovieCut(start: 0.25, end: 0.50, mode: .remove)
        let shortened = try await MovieCutExporter.export(source: source, cut: cut, into: root)

        func brightness(at frame: Int, in movie: URL) async throws -> Int {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let image = try await generator.image(at: CMTime(value: Int64(frame), timescale: 4)).image
            let context = try imageContext(width: 1, height: 1, colorSpace: nil)
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Int(try XCTUnwrap(context.data).load(as: UInt8.self))
        }

        for (frame, originalFrame) in [0, 2, 3].enumerated() {
            let expected = try await brightness(at: originalFrame, in: source)
            let actual = try await brightness(at: frame, in: shortened)
            XCTAssertEqual(actual, expected, accuracy: 10, "Image \(frame) après découpe")
        }
    }

    func testCancelledCutLeavesOnlyTheOriginalFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Original.mp4")
        try await Self.writeTestMovie(at: source)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MovieCutExporter.export(source: source, cut: MovieCut(start: 0.25, end: 0.75), into: root)
        }
        do {
            _ = try await task.value
            XCTFail("L’export annulé a produit un fichier")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [source.lastPathComponent])
    }

    @MainActor func testRecordingAndGalleryReuseThePhotoWindowAndStopPreviousPlayback() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("Prise.mp4")
        try await Self.writeTestMovie(at: url)
        let history = CaptureHistory(directory: root.appendingPathComponent("Historique"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var shown: NSWindowController?
        let app = AppDelegate(pasteboard: board, history: history, downloads: { root }, present: { shown = $0 })
        let ctx = try imageContext(width: 240, height: 128, colorSpace: nil)
        await app.acceptCapture(try XCTUnwrap(ctx.makeImage()), action: .annotate)
        let photoEditor = try XCTUnwrap(shown as? Editor)
        let photo = try XCTUnwrap(history.entries.first)
        let originalWindow = try XCTUnwrap(photoEditor.window)
        let note = Annotation.text("Test", CGPoint(x: 10, y: 30), CGColor(gray: 0.3, alpha: 1), 18)
        photoEditor.canvas.document.append(note)

        let recording = try await app.acceptMovie(at: url, date: Date())
        let movie = try XCTUnwrap(shown as? MovieEditor)
        XCTAssertIdentical(movie.window, originalWindow)
        XCTAssertIdentical(originalWindow.windowController, movie)
        XCTAssertNil(photoEditor.window)
        XCTAssertEqual(movie.historyID, recording.id)
        try await waitForPlayback(movie.playback)
        XCTAssertEqual(movie.playback.player.rate, 0)
        movie.copy(nil)
        let pasted = try XCTUnwrap((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first)
        XCTAssertEqual(pasted.resolvingSymlinksInPath().path, url.resolvingSymlinksInPath().path)
        let tray = try XCTUnwrap(originalWindow.contentView?.subviews.compactMap { $0 as? NSHostingView<RecentCaptures> }.first)
        XCTAssertEqual(tray.rootView.current.id, recording.id)
        XCTAssertEqual(history.recent(including: recording).map(\.id), [recording.id, photo.id])
        movie.playback.player.isMuted = true
        movie.playback.player.play()
        tray.rootView.open(photo)
        let restored = try XCTUnwrap(shown as? Editor)
        XCTAssertIdentical(restored.window, originalWindow)
        guard case let .text(value, point, _, format) = try XCTUnwrap(restored.canvas.document.annotations.first)
        else { return XCTFail("Annotation texte attendue") }
        XCTAssertEqual(value, "Test")
        XCTAssertEqual(point, CGPoint(x: 10, y: 30))
        XCTAssertEqual(format, note.textFormat)
        XCTAssertNil(movie.playback.player.currentItem)
        XCTAssertEqual(movie.playback.player.rate, 0)

        app.showHistory()
        let gallery = try XCTUnwrap(shown as? HistoryWindow)
        let grid = try XCTUnwrap(gallery.window?.contentView as? NSHostingView<HistoryGallery>)
        grid.rootView.open(recording)
        let fromGallery = try XCTUnwrap(shown as? MovieEditor)
        XCTAssertIdentical(fromGallery.window, originalWindow)
        app.openRecord(recording)
        XCTAssertIdentical(shown, fromGallery)
        XCTAssertFalse(originalWindow.isVisible)
        fromGallery.close()
        XCTAssertNil(fromGallery.playback.player.currentItem)
    }

    @MainActor func testCutPreviewExportAndNavigationDuringASecondExport() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("Original.mp4")
        try await Self.writeTestMovie(at: url)
        let originalBytes = try Data(contentsOf: url)
        let library = root.appendingPathComponent("Historique")
        let history = CaptureHistory(directory: library)
        var shown: NSWindowController?
        let app = AppDelegate(history: history, downloads: { root }, present: { shown = $0 })
        let original = try await app.acceptMovie(at: url, date: Date(timeIntervalSince1970: 1))
        let first = try XCTUnwrap(shown as? MovieEditor)
        let window = try XCTUnwrap(first.window)
        let model = first.playback
        try await waitForPlayback(model)
        model.player.isMuted = true
        model.beginCut()
        XCTAssertFalse(model.canSave)
        model.move(.start, to: 0.25)
        model.move(.end, to: 0.75)
        XCTAssertTrue(model.canSave)
        model.togglePreview()
        for _ in 0..<150 where !model.previewing { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(model.previewing)
        XCTAssertTrue(model.player.currentItem?.asset is AVComposition)
        model.togglePreview()
        XCTAssertFalse(model.previewing)
        XCTAssertTrue(model.player.currentItem?.asset is AVURLAsset)
        model.save()
        let saving = try XCTUnwrap(model.exportTask)
        model.save()
        await saving.value
        let excerpt = try XCTUnwrap(shown as? MovieEditor)
        XCTAssertIdentical(excerpt.window, window)
        XCTAssertNotEqual(excerpt.historyID, original.id)
        XCTAssertEqual(history.entries.count, 2, model.message ?? "Extrait manquant")
        let saved = try XCTUnwrap(history.entries.first { $0.id == excerpt.historyID }?.movie)
        XCTAssertEqual(saved.duration, 0.5, accuracy: 0.05)
        XCTAssertTrue(try saved.fileURL().lastPathComponent.hasPrefix("Extrait "))
        XCTAssertEqual(try Data(contentsOf: url), originalBytes)

        app.openRecord(original)
        let second = try XCTUnwrap(shown as? MovieEditor)
        try await waitForPlayback(second.playback)
        second.playback.beginCut()
        second.playback.choose(.remove)
        second.playback.move(.start, to: 0.25)
        second.playback.move(.end, to: 0.5)
        second.playback.save()
        let background = try XCTUnwrap(second.playback.exportTask)
        let ctx = try imageContext(width: 48, height: 32, colorSpace: nil)
        await app.acceptCapture(try XCTUnwrap(ctx.makeImage()), action: .annotate)
        let photoEditor = try XCTUnwrap(shown as? Editor)
        await background.value
        XCTAssertIdentical(shown, photoEditor)
        XCTAssertIdentical(photoEditor.window, window)
        let shortened = try XCTUnwrap(history.entries.compactMap(\.movie).first { $0.exportedURL.lastPathComponent.hasPrefix("Vidéo coupée ") })
        XCTAssertEqual(shortened.duration, 0.75, accuracy: 0.05)
        XCTAssertEqual(try Data(contentsOf: url), originalBytes)
        let reloaded = CaptureHistory(directory: library)
        try reloaded.load()
        XCTAssertEqual(reloaded.entries.count, 4)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".Katchik-") })
        photoEditor.close()
    }
}

@MainActor private final class FixtureMovieSegment: MovieSegment {
    let source: URL
    let output: URL
    let started: () -> Void
    private var completion: CheckedContinuation<Void, Never>?

    init(source: URL, output: URL, started: @escaping () -> Void) {
        self.source = source; self.output = output; self.started = started
    }

    func record() async throws {
        try FileManager.default.copyItem(at: source, to: output)
        await withCheckedContinuation { completion in
            self.completion = completion
            started()
        }
    }

    func stop() { completion?.resume(); completion = nil }
}

extension MovieTests {
    @MainActor func testPauseResumeAndStopWhilePausedFromActualMenu() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Vidéo disponible à partir de macOS 15") }
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let downloads = root.appendingPathComponent("Sorties")
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mp4")
        try await Self.writeTestMovie(at: source)
        let app = AppDelegate(downloads: { downloads }, present: { _ in })
        let menu = app.makeStatusMenu()
        let pause = try XCTUnwrap(menu.items.first { $0.title == "Mettre la vidéo en pause" })
        XCTAssertTrue(pause.isHidden)
        let destination = try MovieDestination(in: downloads, container: .mp4)
        var intervals = 0
        let result = Task { @MainActor in
            try await app.recordMovie(into: destination, makeSegment: { output, started in
                intervals += 1
                return FixtureMovieSegment(source: source, output: output, started: started)
            }, didStart: {})
        }
        func waitForAction(_ title: String) async throws {
            for _ in 0..<150 {
                app.menuNeedsUpdate(menu)
                if !pause.isHidden && pause.isEnabled && pause.title == title { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("Commande absente : \(title)")
            throw MovieError.finalization
        }
        func click(_ item: NSMenuItem) throws {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        try await waitForAction("Mettre la vidéo en pause")
        try click(pause)
        try await waitForAction("Reprendre la vidéo")
        XCTAssertEqual(intervals, 1)
        XCTAssertTrue(try fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).isEmpty)
        try click(pause)
        try await waitForAction("Mettre la vidéo en pause")
        XCTAssertEqual(intervals, 2)
        try click(pause)
        try await waitForAction("Reprendre la vidéo")
        try click(try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Arrêter la vidéo") }))
        let final = try await result.value
        XCTAssertEqual(try fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: nil).map(\.lastPathComponent), [final.lastPathComponent])
        let asset = AVURLAsset(url: final)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.025)
        let track = try await asset.loadTracks(withMediaType: .video).first
        let formats = try await XCTUnwrap(track).load(.formatDescriptions)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(try XCTUnwrap(formats.first)), kCMVideoCodecType_H264)
    }

    func testJoinedRecordingPreservesAudioTracksAndTheirOffsets() async throws {
        let fm = FileManager.default
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let picture = root.appendingPathComponent("picture.mp4")
        let audioURL = root.appendingPathComponent("sound.caf")
        try await Self.writeTestMovie(at: picture)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        do {
            let sound = try AVAudioFile(forWriting: audioURL, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.floatChannelData).pointee
            for i in 0..<Int(buffer.frameLength) { samples[i] = Float(sin(Double(i) * 0.1)) * 0.2 }
            try sound.write(from: buffer)
        }
        let composition = AVMutableComposition()
        let pictureAsset = AVURLAsset(url: picture), soundAsset = AVURLAsset(url: audioURL)
        let imageTracks = try await pictureAsset.loadTracks(withMediaType: .video)
        let audioTracks = try await soundAsset.loadTracks(withMediaType: .audio)
        let one = CMTime(value: 1, timescale: 1)
        let video = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        try video.insertTimeRange(CMTimeRange(start: .zero, duration: one), of: XCTUnwrap(imageTracks.first), at: .zero)
        for offset in [1, 2] {
            let target = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try target.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 2)),
                                       of: XCTUnwrap(audioTracks.first), at: CMTime(value: Int64(offset), timescale: 10))
        }
        let segment = root.appendingPathComponent("segment.mov")
        let writer = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await writer.export(to: segment, as: .mov)
        let output = root.appendingPathComponent("final.mov")
        try await MovieJoin.write([segment, segment], to: output, as: .mov)
        let combined = AVURLAsset(url: output)
        let duration = try await combined.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.025)
        let tracks = try await combined.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        for (index, track) in tracks.enumerated() {
            let pieces = try await track.load(.segments).filter { !$0.isEmpty }
            let start = Double(index + 1) / 10
            XCTAssertTrue(pieces.contains { abs($0.timeMapping.target.start.seconds - start) < 0.025 })
            XCTAssertTrue(pieces.contains { abs($0.timeMapping.target.start.seconds - (1 + start)) < 0.025 })
        }
    }
}

extension MovieTests {
    @MainActor func testInterruptedAssemblyKeepsEveryRecordedPart() async throws {
        let fm = FileManager.default
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let destination = try MovieDestination(in: root, container: .mp4)
        let good = destination.segment(1), broken = destination.segment(2)
        try await Self.writeTestMovie(at: good)
        let original = try Data(contentsOf: good)
        try Data([1, 2, 3]).write(to: broken)
        do {
            _ = try await destination.finish([good, broken])
            XCTFail("Un segment illisible doit interrompre l’assemblage")
        } catch { _ = destination.recoverParts(after: error) }
        let saved = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertEqual(saved.count, 1)
        let directory = try XCTUnwrap(saved.first)
        XCTAssertFalse(directory.lastPathComponent.hasPrefix("."))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(good.lastPathComponent)), original)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(broken.lastPathComponent)), Data([1, 2, 3]))
    }
}

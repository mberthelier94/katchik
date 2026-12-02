import AppKit
import AVFoundation
import Darwin
import ScreenCaptureKit

enum MoviePhase {
    case idle, selecting, starting, recording, pausing, paused, saving

    var title: String {
        switch self {
        case .idle: return CaptureAction.video.title
        case .selecting: return "Annuler le cadrage"
        case .starting, .recording, .pausing, .paused: return "Arrêter la vidéo"
        case .saving: return "Finalisation de la vidéo…"
        }
    }
}

func movieTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
    let n = Int(seconds)
    return n >= 3600 ? String(format: "%ld:%02ld:%02ld", n / 3600, n / 60 % 60, n % 60)
                     : String(format: "%ld:%02ld", n / 60, n % 60)
}

struct MovieRegion {
    let display: CaptureDisplay
    let sourceRect: CGRect
    let dimensions: CGSize

    init(rect: CGRect, displays: [CaptureDisplay], resolution: MovieResolution) throws {
        guard rect.width >= 2, rect.height >= 2, let display = displays.first(where: { $0.frame.contains(rect) })
        else { throw MovieError.display }
        self.display = display
        sourceRect = display.sourceRect(for: rect)
        dimensions = resolution.fit(CGSize(width: rect.width * display.scale, height: rect.height * display.scale))
    }

    @available(macOS 15, *)
    func configuration(for settings: MovieSettings) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = Int(dimensions.width)
        config.height = Int(dimensions.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.fps))
        config.showsCursor = settings.cursor
        config.capturesAudio = settings.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = settings.microphone != .off
        if case .device(let id) = settings.microphone { config.microphoneCaptureDeviceID = id }
        return config
    }
}

struct MovieDestination {
    let partial: URL
    private let directory: URL
    private let stem: String

    init(in directory: URL, container: MovieContainer, date: Date = Date(), prefix: String = "Vidéo") throws {
        self.directory = directory
        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.dateFormat = "yyyy-MM-dd HH.mm.ss"
        stem = prefix + " " + dateFormat.string(from: date)
        let stage = directory.appendingPathComponent(".Katchik-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        partial = stage.appendingPathComponent("Enregistrement").appendingPathExtension(container.rawValue)
    }

    static func hasBytes(at url: URL) -> Bool { ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 }
    var hasBytes: Bool { Self.hasBytes(at: partial) }

    func segment(_ index: Int) -> URL {
        partial.deletingLastPathComponent().appendingPathComponent(String(format: "Partie %03d", index))
            .appendingPathExtension(partial.pathExtension)
    }

    func finish(_ parts: [URL]) async throws -> URL {
        guard let first = parts.first, let container = MovieContainer(rawValue: partial.pathExtension) else { throw MovieError.empty }
        if parts.count == 1 { try FileManager.default.moveItem(at: first, to: partial) }
        else { try await MovieJoin.write(parts, to: partial, as: container.fileType) }
        let url = try publish()
        for part in parts { try? FileManager.default.removeItem(at: part) }
        removeEmptyStage()
        return url
    }

    func recoverParts(after error: Error) -> Error {
        let stage = partial.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)) ?? []
        let parts = files.filter { $0 != partial && Self.hasBytes(at: $0) }
        if parts.isEmpty {
            for file in files where file != partial { try? FileManager.default.removeItem(at: file) }
            return recover(after: error)
        }
        // Keep completed intervals recoverable, even if a disk error interrupts the final assembly.
        let recovery = directory.appendingPathComponent(stem + " - parties " + UUID().uuidString.prefix(8))
        let retained = renamex_np(stage.path, recovery.path, UInt32(RENAME_EXCL)) == 0 ? recovery : stage
        return NSError(domain: "Katchik.Video", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "\(error.localizedDescription)\n\nLes parties enregistrées se trouvent dans \(retained.path)."
        ])
    }

    func publish(interrupted: Bool = false) throws -> URL {
        guard hasBytes else { throw MovieError.empty }
        let title = interrupted ? stem + " - interrompue" : stem
        var index = 1
        while true {
            let name = index == 1 ? title : "\(title) (\(index))"
            let target = directory.appendingPathComponent(name).appendingPathExtension(partial.pathExtension)
            // Both paths are on the same volume. Concurrent stops must never replace an existing movie.
            if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                removeEmptyStage()
                return target
            }
            let code = errno
            guard code == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
            index += 1
        }
    }

    private func removeEmptyStage() { _ = rmdir(partial.deletingLastPathComponent().path) }

    func discard() {
        try? FileManager.default.removeItem(at: partial)
        removeEmptyStage()
    }

    func recover(after error: Error) -> Error {
        guard hasBytes else {
            discard()
            return error
        }
        let retained = (try? publish(interrupted: true)) ?? partial
        return NSError(domain: "Katchik.Video", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "\(error.localizedDescription)\n\nLes données de la prise ont été conservées dans \(retained.path)."
        ])
    }
}

/// ScreenCaptureKit finalizes the container asynchronously, after the last audio and video samples.
@available(macOS 15, *)
@MainActor final class NativeMovieSegment: NSObject, MovieSegment, SCStreamDelegate, SCRecordingOutputDelegate {
    private let filter: SCContentFilter
    private let configuration: SCStreamConfiguration
    private let outputConfiguration: SCRecordingOutputConfiguration
    private let onStart: () -> Void
    private lazy var stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    private lazy var output = SCRecordingOutput(configuration: outputConfiguration, delegate: self)
    private var startedStream = false
    private var stopRequested = false
    private var stoppingStream = false
    private var streamEnded = false
    private var result: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?
    private var deadline: Task<Void, Never>?

    init(filter: SCContentFilter, configuration: SCStreamConfiguration, settings: MovieSettings,
         file: URL, onStart: @escaping () -> Void) throws {
        self.filter = filter
        self.configuration = configuration
        self.onStart = onStart
        let output = SCRecordingOutputConfiguration()
        guard output.availableVideoCodecTypes.contains(settings.codec.avType),
              output.availableOutputFileTypes.contains(settings.container.fileType) else { throw MovieError.unsupported }
        output.outputURL = file
        output.videoCodecType = settings.codec.avType
        output.outputFileType = settings.container.fileType
        outputConfiguration = output
    }

    func record() async throws {
        defer { stop() }
        guard !stopRequested else { throw CancellationError() }
        try stream.addRecordingOutput(output)
        Task {
            guard !stopRequested else { finish(.failure(CancellationError())); return }
            do {
                try await stream.startCapture()
                startedStream = true
                if stopRequested { stop() }
            } catch {
                finish(.failure(error))
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if let result { continuation.resume(with: result) } else { waiter = continuation }
        }
    }

    func stop() {
        stopRequested = true
        allowTimeToFinish(or: MovieError.finalization)
        guard startedStream, !stoppingStream, !streamEnded else { return }
        stoppingStream = true
        stream.stopCapture { [weak self] error in
            Task { @MainActor in
                if error == nil { self?.streamEnded = true }
            }
        }
    }

    private func allowTimeToFinish(or error: Error) {
        guard result == nil, deadline == nil else { return }
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            self?.finish(.failure(error))
        }
    }

    private func finish(_ value: Result<Void, Error>) {
        guard result == nil else { return }
        result = value
        deadline?.cancel()
        deadline = nil
        waiter?.resume(with: value)
        waiter = nil
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            if !self.stopRequested, self.result == nil { self.onStart() }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish(.success(())) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.streamEnded = true
            self.allowTimeToFinish(or: error)
        }
    }
}

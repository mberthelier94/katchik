import AVFoundation

@MainActor protocol MovieSegment: AnyObject {
    func record() async throws
    func stop()
}

/// Each active interval owns its stream, including its audio inputs. A paused take owns no live stream.
@MainActor final class PausableMovieSession {
    typealias MakeSegment = (URL, @escaping () -> Void) throws -> MovieSegment
    private let destination: MovieDestination
    private let makeSegment: MakeSegment
    private let onPhase: (MoviePhase) -> Void
    private var active: MovieSegment?
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var phase: MoviePhase = .starting {
        didSet { if phase != oldValue { onPhase(phase) } }
    }

    init(destination: MovieDestination, makeSegment: @escaping MakeSegment, onPhase: @escaping (MoviePhase) -> Void) {
        self.destination = destination
        self.makeSegment = makeSegment
        self.onPhase = onPhase
    }

    func pause() {
        guard phase == .recording else { return }
        phase = .pausing
        active?.stop()
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .starting
        wake()
    }

    func stop() {
        guard phase != .saving else { return }
        phase = .saving
        active?.stop()
        wake()
    }

    private func wake() {
        let signal = waiting
        waiting = nil
        signal?.resume()
    }

    func record() async throws -> URL {
        var parts: [URL] = []
        do {
            while phase != .saving {
                let part = destination.segment(parts.count + 1)
                let segment = try makeSegment(part) { [weak self] in
                    if self?.phase == .starting { self?.phase = .recording }
                }
                active = segment
                do { try await segment.record() }
                catch {
                    // A stop while the next stream is opening must still publish the completed intervals.
                    if phase == .saving && !parts.isEmpty && !MovieDestination.hasBytes(at: part) {
                        try? FileManager.default.removeItem(at: part)
                        break
                    }
                    throw error
                }
                active = nil
                if MovieDestination.hasBytes(at: part) { parts.append(part) }
                else if phase != .saving || parts.isEmpty { throw MovieError.empty }
                else { try? FileManager.default.removeItem(at: part) }
                if phase == .pausing {
                    await withCheckedContinuation { signal in
                        waiting = signal
                        phase = .paused
                    }
                } else {
                    phase = .saving
                }
            }
            active = nil
            guard !parts.isEmpty else { throw CancellationError() }
            return try await destination.finish(parts)
        } catch {
            active = nil
            phase = .saving
            throw destination.recoverParts(after: error)
        }
    }
}

enum MovieJoin {
    static func write(_ parts: [URL], to output: URL, as type: AVFileType) async throws {
        let composition = AVMutableComposition()
        var destinations: [AVMediaType: [AVMutableCompositionTrack]] = [:]
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration > .zero else { throw MovieError.empty }
            let interval = CMTimeRange(start: .zero, duration: duration)
            for media in [AVMediaType.video, .audio] {
                let tracks = try await asset.loadTracks(withMediaType: media)
                if media == .video && tracks.isEmpty { throw MovieError.empty }
                var targets = destinations[media] ?? []
                for (index, source) in tracks.enumerated() {
                    if index == targets.count {
                        guard let track = composition.addMutableTrack(withMediaType: media, preferredTrackID: kCMPersistentTrackID_Invalid)
                        else { throw MovieCutError.format }
                        if media == .video { track.preferredTransform = try await source.load(.preferredTransform) }
                        targets.append(track)
                    }
                    let range = try await source.load(.timeRange).intersection(interval)
                    guard range.duration > .zero else { continue }
                    // Preserve audio lead-in and any genuinely silent interval between samples.
                    try targets[index].insertTimeRange(range, of: source, at: cursor + range.start)
                }
                destinations[media] = targets
            }
            cursor = cursor + duration
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(type) else { throw MovieCutError.format }
        try await export.export(to: output, as: type)
    }
}

import AVFoundation

enum MovieCutMode: String, CaseIterable {
    case keep = "Garder l’extrait"
    case remove = "Retirer le passage"
}

struct MovieCut: Equatable {
    var start: TimeInterval
    var end: TimeInterval
    var mode: MovieCutMode = .keep

    func outputDuration(_ duration: TimeInterval) -> TimeInterval {
        mode == .keep ? end - start : duration - (end - start)
    }

    func isValid(duration: TimeInterval, frame: TimeInterval) -> Bool {
        guard duration.isFinite, start.isFinite, end.isFinite, frame.isFinite, frame > 0,
              start >= 0, end <= duration + 0.00001, start < end else { return false }
        let selected = end - start, remainder = duration - selected
        // Both the kept and removed portions must be long enough to make a cut.
        let minimum = min(frame, duration) - 0.00001
        return selected >= minimum && remainder >= minimum
    }

    func ranges(in duration: CMTime, frame: TimeInterval) throws -> [CMTimeRange] {
        guard isValid(duration: duration.seconds, frame: frame) else { throw MovieCutError.range }
        let scale = max(60_000, duration.timescale)
        let first = CMTime(seconds: start, preferredTimescale: scale)
        let last = end >= duration.seconds ? duration : CMTime(seconds: end, preferredTimescale: scale)
        if mode == .keep { return [CMTimeRange(start: first, end: last)] }
        return [CMTimeRange(start: .zero, end: first), CMTimeRange(start: last, end: duration)]
            .filter { $0.duration > .zero }
    }

    static func frameDuration(of track: AVAssetTrack) async -> TimeInterval {
        if let rate = try? await track.load(.nominalFrameRate), rate.isFinite, rate >= 1 {
            return 1 / min(Double(rate), 240)
        }
        // A static screen recording may have a very low reported rate. Its timeline still supports seeking.
        return 1.0 / 30
    }

    func composition(of asset: AVAsset, video: AVAssetTrack) async throws -> AVMutableComposition {
        let duration = try await asset.load(.duration)
        let ranges = try ranges(in: duration, frame: await Self.frameDuration(of: video))
        let composition = AVMutableComposition()
        var cursor = CMTime.zero
        for range in ranges {
            try Task.checkCancellation()
            try await composition.insertTimeRange(range, of: asset, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        guard let edited = try await composition.loadTracks(withMediaType: .video).first else { throw MovieError.empty }
        edited.preferredTransform = try await video.load(.preferredTransform)
        return composition
    }
}

enum MovieCutError: LocalizedError {
    case range, format, busy
    var errorDescription: String? {
        switch self {
        case .range: return "Déplacez les poignées pour conserver une partie de la vidéo."
        case .format: return "Le Mac n’a pas pu exporter cette vidéo dans son format d’origine."
        case .busy: return "Une copie de cette vidéo est déjà en cours d’enregistrement."
        }
    }
}

enum MovieCutExporter {
    static func export(source: URL, cut: MovieCut, into directory: URL) async throws -> URL {
        try Task.checkCancellation()
        guard let container = MovieContainer(rawValue: source.pathExtension.lowercased()) else { throw MovieCutError.format }
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MovieError.empty }
        let composition = try await cut.composition(of: asset, video: video)
        let formats = try await video.load(.formatDescriptions)
        let hevc = formats.first.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC } ?? false
        let preset = hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: preset),
              session.supportedFileTypes.contains(container.fileType) else { throw MovieCutError.format }
        // Render the kept frames. A container edit list alone can retain a removed GOP and seek into it at a join.
        session.videoComposition = try await AVVideoComposition.videoComposition(withPropertiesOf: composition)
        let destination = try MovieDestination(in: directory, container: container,
                                              prefix: cut.mode == .keep ? "Extrait" : "Vidéo coupée")
        defer { destination.discard() }
        try Task.checkCancellation()
        try await session.export(to: destination.partial, as: container.fileType)
        try Task.checkCancellation()
        return try destination.publish()
    }
}

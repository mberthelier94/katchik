import AVKit
import SwiftUI

enum MovieCutHandle: String {
    case start = "Début", end = "Fin"
}

func movieEditTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max / 100) else { return "0:00,00" }
    let hundredths = Int((seconds * 100).rounded())
    return movieTime(Double(hundredths / 100)) + String(format: ",%02d", hundredths % 100)
}

@MainActor final class MoviePlayback: ObservableObject {
    let url: URL
    let asset: AVURLAsset
    let player: AVPlayer
    private let originalItem: AVPlayerItem
    private let saveCopy: (MovieCut) async throws -> Void
    private var itemObserver: NSKeyValueObservation?
    private var previewTask: Task<Void, Never>?
    private(set) var exportTask: Task<Void, Never>?
    @Published private(set) var duration: TimeInterval
    @Published private(set) var frame = 1.0 / 30
    @Published private(set) var cut: MovieCut
    @Published private(set) var trimming = false
    @Published private(set) var previewing = false
    @Published private(set) var exporting = false
    @Published private(set) var ready = false
    @Published var message: String?

    init(url: URL, duration: TimeInterval, saveCopy: @escaping (MovieCut) async throws -> Void) {
        self.url = url
        self.duration = duration
        self.saveCopy = saveCopy
        cut = MovieCut(start: 0, end: duration)
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        originalItem = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: originalItem)
        itemObserver = originalItem.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.itemObserver != nil else { return }
                self.ready = item.status == .readyToPlay
                if item.status == .failed { self.message = item.error?.localizedDescription ?? MovieError.cannotOpen.localizedDescription }
            }
        }
    }

    var hasValidCut: Bool { cut.isValid(duration: duration, frame: frame) }
    var canSave: Bool { trimming && ready && !exporting && hasValidCut }

    func loadTiming() async {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return }
        let seconds = (try? await asset.load(.duration))?.seconds
        let step = await MovieCut.frameDuration(of: track)
        guard !Task.isCancelled else { return }
        frame = step
        if let seconds, seconds.isFinite, seconds > 0, !trimming {
            duration = seconds
            cut.end = seconds
        }
    }

    func beginCut() {
        guard ready, !exporting else { return }
        player.pause()
        message = nil
        cut = MovieCut(start: 0, end: duration)
        trimming = true
    }

    func cancelCut() {
        guard !exporting else { return }
        stopPreview()
        trimming = false
        message = nil
    }

    func choose(_ mode: MovieCutMode) {
        guard !exporting else { return }
        stopPreview()
        cut.mode = mode
    }

    func move(_ handle: MovieCutHandle, to seconds: TimeInterval) {
        guard trimming, !exporting, seconds.isFinite else { return }
        stopPreview()
        player.pause()
        let step = min(frame, duration)
        let time: TimeInterval
        switch handle {
        case .start:
            time = max(0, min(seconds, cut.end - step))
            cut.start = time
        case .end:
            time = min(duration, max(seconds, cut.start + step))
            cut.end = time
        }
        // The end boundary is exclusive. Show the frame just inside the selected range.
        let previewTime = handle == .end ? max(cut.start, time - step / 2) : time
        let seek = CMTime(seconds: previewTime, preferredTimescale: 60_000)
        player.seek(to: seek, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePreview() {
        if previewing || previewTask != nil { stopPreview(); return }
        guard canSave else { return }
        player.pause()
        message = nil
        let selection = cut
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MovieError.empty }
                let composition = try await selection.composition(of: asset, video: video)
                try Task.checkCancellation()
                let item = AVPlayerItem(asset: composition)
                player.replaceCurrentItem(with: item)
                previewing = true
                // Start just before the join so that a middle cut can be checked immediately.
                let start = selection.mode == .remove ? max(0, selection.start - 2) : 0
                let positioned = await player.seek(to: CMTime(seconds: start, preferredTimescale: 60_000),
                                                   toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                if positioned, player.currentItem === item { player.play() }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            if !Task.isCancelled { previewTask = nil }
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        if previewing {
            player.pause()
            player.replaceCurrentItem(with: originalItem)
            previewing = false
        }
    }

    func save() {
        guard canSave else { return }
        stopPreview()
        player.pause()
        let selection = cut
        exporting = true
        message = nil
        exportTask = Task { [self] in
            defer { exporting = false; exportTask = nil }
            do { try await saveCopy(selection) }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    func close() {
        itemObserver?.invalidate()
        itemObserver = nil
        previewTask?.cancel()
        previewTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

private struct MoviePlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFrameSteppingButtons = true
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

private struct MovieTrimHandle: View {
    @ObservedObject var model: MoviePlayback
    let handle: MovieCutHandle
    let trackWidth: CGFloat
    @State private var initial: TimeInterval?
    private var value: TimeInterval { handle == .start ? model.cut.start : model.cut.end }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: AppPalette.accent))
            Capsule().fill(.white).frame(width: 2, height: 14)
        }
        .frame(width: 13, height: 44)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("movie-cut")).onChanged { drag in
            let origin = initial ?? value
            initial = origin
            model.move(handle, to: origin + Double(drag.translation.width / trackWidth) * model.duration)
        }.onEnded { _ in initial = nil })
        .focusable()
        .onKeyPress(.leftArrow) { model.move(handle, to: value - model.frame); return .handled }
        .onKeyPress(.rightArrow) { model.move(handle, to: value + model.frame); return .handled }
        .accessibilityLabel(handle.rawValue)
        .accessibilityValue(movieEditTime(value))
        .accessibilityAdjustableAction { direction in
            model.move(handle, to: value + (direction == .increment ? model.frame : -model.frame))
        }
        .help("Déplacer la poignée « \(handle.rawValue) ». Les flèches ajustent d’une image.")
    }
}

struct MovieCutThumbnails: View {
    let frames: [CGImage?]

    var body: some View {
        HStack(spacing: 1) {
            ForEach(frames.indices, id: \.self) { i in
                Color(nsColor: AppPalette.toolWell).overlay {
                    if let frame = frames[i] {
                        Image(decorative: frame, scale: 1).resizable().scaledToFill()
                    }
                }.clipped()
            }
        }
        .frame(height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        // The clipped parts of wide thumbnails can overlap the controls above and below the timeline.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MovieCutTimeline: View {
    @ObservedObject var model: MoviePlayback
    @State private var frames = [CGImage?](repeating: nil, count: 8)

    var body: some View {
        GeometryReader { area in
            let inset: CGFloat = 13
            let width = max(1, area.size.width - 2 * inset)
            let start = width * model.cut.start / model.duration
            let end = width * model.cut.end / model.duration
            ZStack(alignment: .leading) {
                MovieCutThumbnails(frames: frames).frame(width: width).offset(x: inset)
                if model.cut.mode == .keep {
                    Rectangle().fill(.black.opacity(0.58)).frame(width: start, height: 38).offset(x: inset)
                    Rectangle().fill(.black.opacity(0.58)).frame(width: width - end, height: 38).offset(x: inset + end)
                } else {
                    Rectangle().fill(.black.opacity(0.65)).frame(width: end - start, height: 38).offset(x: inset + start)
                }
                Rectangle().strokeBorder(Color(nsColor: AppPalette.accent), lineWidth: 2)
                    .frame(width: end - start, height: 40).offset(x: inset + start)
                MovieTrimHandle(model: model, handle: .start, trackWidth: width).offset(x: start)
                MovieTrimHandle(model: model, handle: .end, trackWidth: width).offset(x: inset + end)
            }
            .frame(width: area.size.width, height: 44, alignment: .leading)
            .coordinateSpace(name: "movie-cut")
        }
        .frame(height: 44)
        .task {
            let generator = AVAssetImageGenerator(asset: model.asset)
            generator.maximumSize = CGSize(width: 170, height: 88)
            generator.appliesPreferredTrackTransform = true
            let tolerance = CMTime(seconds: min(0.12, model.duration / 64), preferredTimescale: 60_000)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            for i in frames.indices {
                guard !Task.isCancelled else { return }
                let t = (Double(i) + 0.5) * model.duration / Double(frames.count)
                let result = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 60_000))
                guard !Task.isCancelled else { return }
                frames[i] = result?.image
            }
        }
    }
}

private struct MovieEditorContent: View {
    @ObservedObject var model: MoviePlayback
    let record: CaptureRecord
    let copy: () -> Void
    private var accent: Color { Color(nsColor: AppPalette.accent) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "film").foregroundStyle(accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.url.deletingPathExtension().lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("\(record.width) × \(record.height) px · \(movieEditTime(model.duration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                if !model.trimming {
                    Button(action: model.beginCut) { Label("Découper", systemImage: "scissors") }
                        .disabled(!model.ready || model.duration + 0.00001 < model.frame * 2)
                    Button(action: copy) { Label("Copier", systemImage: "doc.on.doc") }
                }
            }
            .padding(.horizontal, 15).frame(height: 49)
            MoviePlayerSurface(player: model.player).frame(maxWidth: .infinity, maxHeight: .infinity)
            if let message = model.message {
                Text(message).font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            if model.trimming {
                VStack(spacing: 8) {
                    HStack {
                        Picker("Découpe", selection: Binding(get: { model.cut.mode }, set: model.choose)) {
                            ForEach(MovieCutMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(model.exporting)
                        if !model.hasValidCut {
                            Text(model.cut.mode == .keep ? "Déplacez une poignée pour choisir l’extrait à garder."
                                                         : "Déplacez une poignée pour choisir le passage à retirer.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Durée finale  \(movieEditTime(model.cut.outputDuration(model.duration)))")
                            .font(.caption.monospacedDigit()).fixedSize()
                    }
                    MovieCutTimeline(model: model).disabled(model.exporting)
                    HStack(spacing: 8) {
                        Text("Début \(movieEditTime(model.cut.start))   Fin \(movieEditTime(model.cut.end))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer(minLength: 3)
                        if model.exporting {
                            ProgressView().controlSize(.small)
                            Text("Enregistrement…").font(.callout)
                            Button("Annuler l’export") { model.exportTask?.cancel() }
                        } else {
                            Button(model.previewing ? "Quitter l’aperçu" : "Aperçu", action: model.togglePreview)
                                .disabled(!model.previewing && !model.canSave)
                            Button("Annuler", action: model.cancelCut)
                            Button("Enregistrer une copie", action: model.save).buttonStyle(.borderedProminent)
                                .tint(accent).disabled(!model.canSave)
                        }
                    }
                }
                .padding(.horizontal, 15).padding(.vertical, 10)
            }
        }
        .background(Color(nsColor: AppPalette.paper))
        .task { await model.loadTiming() }
    }
}

final class MovieEditor: CaptureEditorWindow, NSMenuItemValidation {
    let playback: MoviePlayback
    private let pasteboard: NSPasteboard
    private let reference: MovieReference

    init(url: URL, record: CaptureRecord, reference: MovieReference, recent: RecentCaptures, pasteboard: NSPasteboard,
         reusing window: NSWindow?, saveCopy: @escaping (MovieCut) async throws -> Void) {
        self.pasteboard = pasteboard
        self.reference = reference
        playback = MoviePlayback(url: url, duration: reference.duration, saveCopy: saveCopy)
        super.init(mediaSize: CGSize(width: record.width, height: record.height), recent: recent, reusing: window)
        guard let root = self.window?.contentView else { return }
        let host = NSHostingView(rootView: MovieEditorContent(model: playback, record: record, copy: { [weak self] in self?.copy(nil) }))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: root.leadingAnchor), host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            host.topAnchor.constraint(equalTo: root.topAnchor), host.bottomAnchor.constraint(equalTo: bottomOfWorkspace(in: root))
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func copy(_ sender: Any?) {
        guard !playback.trimming else { return }
        do {
            try MovieReference.copyFile(at: reference.fileURL(), to: pasteboard)
            playback.message = "Fichier vidéo copié."
        } catch { playback.message = error.localizedDescription }
    }

    @objc func saveCapture(_ sender: Any?) { playback.save() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveCapture(_:)): return playback.canSave
        case #selector(copy(_:)): return !playback.trimming
        default: return true
        }
    }

    override func leaveDocument() { playback.close() }
    func windowDidMiniaturize(_ notification: Notification) { playback.player.pause() }
}

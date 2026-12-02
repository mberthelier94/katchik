import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

enum MovieCodec: String, Codable, CaseIterable {
    case h264, hevc
    var title: String { self == .h264 ? "H.264" : "HEVC (H.265)" }
    var avType: AVVideoCodecType { self == .h264 ? .h264 : .hevc }
}

enum MovieContainer: String, Codable, CaseIterable {
    case mp4, mov
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
}

enum MovieResolution: Int, Codable, CaseIterable {
    case hd = 720, fullHD = 1080, uhd = 2160
    var title: String { self == .uhd ? "4K (2160p)" : "\(rawValue)p" }

    func fit(_ pixels: CGSize) -> CGSize {
        let short = CGFloat(rawValue), long: CGFloat = self == .hd ? 1280 : (self == .fullHD ? 1920 : 3840)
        let scale = min(1, long / max(pixels.width, pixels.height), short / min(pixels.width, pixels.height))
        func even(_ value: CGFloat) -> CGFloat { max(2, floor(value * scale / 2) * 2) }
        return CGSize(width: even(pixels.width), height: even(pixels.height))
    }
}

enum MovieMicrophone: Hashable, Codable {
    case off, systemDefault, device(String)
}

struct MovieSettings: Equatable, Codable {
    static let rates = [15, 24, 25, 30, 50, 60]
    var fps = 30
    var codec = MovieCodec.h264
    var container = MovieContainer.mp4
    var resolution = MovieResolution.fullHD
    var microphone = MovieMicrophone.off
    var systemAudio = false
    var cursor = true
}

struct MicrophoneChoice: Identifiable, Equatable {
    let id: String
    let name: String
}

enum MovieError: LocalizedError {
    case unsupported, display, microphoneMissing, microphoneDenied, empty, finalization, missingFile, changedFile, cannotOpen

    var errorDescription: String? {
        switch self {
        case .unsupported: return "Cette combinaison de format et de codec n’est pas disponible sur ce Mac."
        case .display: return "Retracez une zone de vidéo sur un écran connecté."
        case .microphoneMissing: return "Le microphone choisi est déconnecté. Choisissez une autre entrée ou « Sans micro »."
        case .microphoneDenied: return "Autorisez Katchik dans Réglages Système › Confidentialité et sécurité › Microphone, ou choisissez « Sans micro »."
        case .empty: return "La prise s’est terminée avant l’écriture de la première image."
        case .finalization: return "macOS n’a pas confirmé la fin de l’écriture de la vidéo."
        case .missingFile: return "Le fichier vidéo a été déplacé ou supprimé. Vérifiez le dossier Téléchargements."
        case .changedFile: return "Le fichier à cet emplacement ne correspond plus à la vidéo enregistrée. Vérifiez son emplacement dans le Finder."
        case .cannotOpen: return "Katchik n’a pas pu lire ce fichier vidéo."
        }
    }
}

@MainActor final class MoviePreferences: ObservableObject {
    static let key = "movieSettings"
    private let defaults: UserDefaults
    let codecs: [MovieCodec]
    let containers: [MovieContainer]
    @Published var value: MovieSettings {
        didSet { if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: Self.key) } }
    }
    @Published private(set) var microphones: [MicrophoneChoice] = []
    @Published private(set) var microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    var microphoneDenied: Bool { microphoneAccess == .denied || microphoneAccess == .restricted }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if #available(macOS 15, *) {
            let config = SCRecordingOutputConfiguration()
            codecs = MovieCodec.allCases.filter { config.availableVideoCodecTypes.contains($0.avType) }
            containers = MovieContainer.allCases.filter { config.availableOutputFileTypes.contains($0.fileType) }
        } else {
            codecs = []
            containers = []
        }
        var saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(MovieSettings.self, from: $0) } ?? MovieSettings()
        if !MovieSettings.rates.contains(saved.fps) { saved.fps = 30 }
        if !codecs.contains(saved.codec), let first = codecs.first { saved.codec = first }
        if !containers.contains(saved.container), let first = containers.first { saved.container = first }
        value = saved
    }

    func refreshDevices() {
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                      position: .unspecified).devices
        microphones = devices.map { MicrophoneChoice(id: $0.uniqueID, name: $0.localizedName) }
        microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    private static func hasMicrophoneAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined { return await AVCaptureDevice.requestAccess(for: .audio) }
        return status == .authorized
    }

    func authorizeMicrophone() async {
        _ = await Self.hasMicrophoneAccess()
        refreshDevices()
    }

    static func prepareMicrophone(_ choice: MovieMicrophone) async throws {
        guard choice != .off else { return }
        guard await hasMicrophoneAccess() else { throw MovieError.microphoneDenied }
        let device: AVCaptureDevice?
        switch choice {
        case .off: return
        case .systemDefault: device = AVCaptureDevice.default(for: .audio)
        case .device(let id): device = AVCaptureDevice(uniqueID: id)
        }
        guard let device, device.isConnected, device.hasMediaType(.audio) else { throw MovieError.microphoneMissing }
    }
}

struct MovieSettingsView: View {
    @ObservedObject var preferences: MoviePreferences
    let showHome: () -> Void
    let record: () -> Void
    let shortcut: String
    private var missing: Bool {
        if case .device(let id) = preferences.value.microphone { return !preferences.microphones.contains { $0.id == id } }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Image(systemName: "video.fill").font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color(nsColor: AppPalette.accent))
                    .frame(width: 46, height: 46).background(Color(nsColor: AppPalette.accentWash), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Réglages vidéo").font(.system(size: 23, weight: .bold, design: .rounded))
                    Text("Ces réglages s’appliquent à la prochaine prise.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                HomeButton(action: showHome)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 11) {
                GridRow {
                    Text("Cadence maximale")
                    Picker("Cadence maximale", selection: $preferences.value.fps) {
                        ForEach(MovieSettings.rates, id: \.self) { Text("\($0) images/s").tag($0) }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Format et codec")
                    HStack {
                        Picker("Format du fichier", selection: $preferences.value.container) {
                            ForEach(preferences.containers, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                        }.labelsHidden()
                        Picker("Codec vidéo", selection: $preferences.value.codec) {
                            ForEach(preferences.codecs, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden()
                    }
                }
                GridRow {
                    Text("Résolution maximale")
                    Picker("Résolution maximale", selection: $preferences.value.resolution) {
                        ForEach(MovieResolution.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Pointeur")
                    Toggle("Afficher le pointeur", isOn: $preferences.value.cursor)
                }
                Divider().gridCellColumns(2)
                GridRow {
                    Text("Microphone")
                    Picker("Microphone", selection: $preferences.value.microphone) {
                        Text("Sans micro").tag(MovieMicrophone.off)
                        Text("Micro par défaut du Mac").tag(MovieMicrophone.systemDefault)
                        ForEach(preferences.microphones) { Text($0.name).tag(MovieMicrophone.device($0.id)) }
                        if missing { Text("Micro déconnecté").tag(preferences.value.microphone) }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Son interne")
                    Toggle("Enregistrer le son du Mac", isOn: $preferences.value.systemAudio)
                }
            }
            .font(.system(size: 13))
            if preferences.value.microphone != .off && preferences.microphoneAccess == .notDetermined {
                Button("Autoriser l’accès au microphone…") {
                    Task { await preferences.authorizeMicrophone() }
                }.buttonStyle(.link)
            } else if missing {
                Text("Le micro choisi est déconnecté. Sélectionnez une autre entrée.")
                    .foregroundStyle(Color(nsColor: AppPalette.accent)).font(.caption)
            } else if preferences.value.microphone != .off && preferences.microphoneDenied {
                Button("Autoriser le microphone dans les réglages du Mac…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(.link)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Enregistrement dans Téléchargements").font(.caption.weight(.medium))
                    Text(shortcut.isEmpty ? "Arrêt depuis la barre des menus." : "Arrêt depuis la barre des menus ou \(shortcut).")
                        .foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                Button(action: record) { Label("Choisir la zone", systemImage: "viewfinder") }
                    .buttonStyle(.borderedProminent).tint(Color(nsColor: AppPalette.accent)).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(missing || (preferences.value.microphone != .off && preferences.microphoneDenied)
                              || preferences.codecs.isEmpty || preferences.containers.isEmpty)
            }
        }
        .padding(22).frame(width: 472).foregroundStyle(Color(nsColor: AppPalette.text))
        .background(Color(nsColor: AppPalette.paper))
        .onAppear { preferences.refreshDevices() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in preferences.refreshDevices() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in preferences.refreshDevices() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in preferences.refreshDevices() }
    }
}

@MainActor final class MovieSettingsWindow: NSWindowController {
    init(preferences: MoviePreferences, shortcut: String, showHome: @escaping () -> Void, record: @escaping () -> Void) {
        let host = NSHostingController(rootView: MovieSettingsView(preferences: preferences, showHome: showHome, record: record, shortcut: shortcut))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "Réglages vidéo · Katchik"
        window.titleVisibility = .hidden
        window.backgroundColor = AppPalette.paper
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

import AppKit
import SwiftUI

@MainActor protocol LauncherShortcuts {
    func shortcut(for action: CaptureAction) -> Shortcut
    func isActive(_ action: CaptureAction) -> Bool
    func set(_ candidate: Shortcut, for action: CaptureAction) throws
}

extension GlobalShortcuts: LauncherShortcuts {}

struct HomeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("Accueil", systemImage: "house") }
            .help("Choisir un type de capture (⌘N)")
    }
}

struct HeaderButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let ink = Color(nsColor: prominent ? AppPalette.onPrimary : AppPalette.text)
        return configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(minWidth: 32, minHeight: controlSize == .small ? 25 : 32)
            .background {
                shape.fill(prominent ? Color(nsColor: AppPalette.primary) : Color.clear)
                shape.fill(ink.opacity(configuration.isPressed ? 0.14 : hovered ? 0.07 : 0))
                if !prominent { shape.strokeBorder(Color(nsColor: AppPalette.line)) }
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.5)
            .onHover { hovered = $0 }
    }
}

@MainActor private final class LauncherState: ObservableObject {
    @Published var granted = false
    @Published var moviePhase = MoviePhase.idle
    @Published var shortcuts: [CaptureAction: String] = [:]
    @Published var recording: CaptureAction?
    @Published var message = ""
    @Published var warning = false
}

private struct LauncherButtonStyle: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(tint.opacity(configuration.isPressed ? 0.13 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct LauncherContent: View {
    @ObservedObject var state: LauncherState
    let icon: NSImage
    let capture: (CaptureAction) -> Void
    let changeShortcut: (CaptureAction) -> Void
    let history: () -> Void
    let access: () -> Void
    let settings: () -> Void
    private let ink = Color(nsColor: AppPalette.text)
    private let secondary = Color(nsColor: AppPalette.secondary)
    private let accent = Color(nsColor: AppPalette.accent)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: 62, height: 62).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Katchik").font(.system(size: 32, weight: .bold, design: .rounded)).tracking(-1.5)
                    Text(CaptureAction.available.contains(.video) ? "Captures d’écran et vidéos" : "Capture d’écran").font(.system(size: 12, weight: .medium)).foregroundStyle(secondary)
                }
                Spacer()
                Button(action: history) {
                    Label("Historique", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(HeaderButtonStyle())
                .help("Ouvrir l’historique des captures (⌘Y)")
                Button(action: settings) {
                    Image(systemName: "gearshape").font(.system(size: 15, weight: .medium))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(LauncherButtonStyle(tint: ink))
                .accessibilityLabel("Réglages").help("Réglages de Katchik (⌘,)")
            }
            if !state.granted {
                HStack(spacing: 10) {
                    Image(systemName: "lock.display").font(.system(size: 19, weight: .medium))
                        .foregroundStyle(accent).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Accès à l’écran requis").font(.system(size: 13, weight: .semibold))
                        Text("Activez Katchik dans les réglages du Mac.").font(.system(size: 11)).foregroundStyle(secondary)
                    }
                    Spacer(minLength: 4)
                    Button(action: access) {
                        Text("Autoriser…").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent).padding(.horizontal, 9).frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: AppPalette.surface)))
                    }
                    .buttonStyle(LauncherButtonStyle(tint: accent)).accessibilityLabel("Autoriser la capture d’écran")
                }
                .padding(.horizontal, 13).frame(height: 54)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: AppPalette.accentWash)))
            }
            VStack(spacing: 8) {
                actionRow(.annotate)
                actionRow(.copy)
                if CaptureAction.available.contains(.video) { actionRow(.video) }
            }
            HStack(spacing: 6) {
                Image(systemName: state.warning ? "exclamationmark.circle" : "keyboard").accessibilityHidden(true)
                Text(state.message).lineLimit(2)
                Spacer(minLength: 4)
                if state.granted {
                    Button(action: access) {
                        Image(systemName: "checkmark.shield").frame(width: 24, height: 24)
                    }
                    .buttonStyle(LauncherButtonStyle(tint: ink)).accessibilityLabel("Écran autorisé")
                    .help("Écran autorisé · Consulter les réglages")
                }
            }
            .font(.system(size: 11)).foregroundStyle(state.warning ? accent : secondary)
            .frame(minHeight: 24)
        }
        .padding(.horizontal, 22).padding(.top, 5).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(ink)
        .background(Color(nsColor: AppPalette.paper))
    }

    private func actionRow(_ action: CaptureAction) -> some View {
        let primary = action == .annotate
        let foreground = primary ? Color(nsColor: AppPalette.onPrimary) : ink
        let subtext = primary ? foreground.opacity(0.79) : secondary
        let title = action == .video ? state.moviePhase.title : action.title
        let symbol: String
        let subtitle: String
        switch action {
        case .annotate: symbol = "pencil.tip.crop.circle"; subtitle = "Ouvrir dans l’éditeur"
        case .copy: symbol = "doc.on.doc"; subtitle = "Envoyer dans le presse-papiers"
        case .video:
            symbol = state.moviePhase == .idle ? "video" : "stop.circle.fill"
            switch state.moviePhase {
            case .idle: subtitle = "Enregistrer dans Téléchargements"
            case .paused, .pausing: subtitle = "Prise en pause · Reprise depuis la barre des menus"
            default: subtitle = "Enregistrement de la zone sélectionnée"
            }
        }
        let recording = state.recording == action
        let keyText = recording ? "Saisir…" : (state.shortcuts[action] ?? "")
        return HStack(spacing: 3) {
            Button { capture(action) } label: {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 21, weight: .medium))
                        .foregroundStyle(primary ? Color(nsColor: AppPalette.onPrimaryAccent) : accent)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 10).fill(primary ? foreground.opacity(0.09) : Color(nsColor: AppPalette.accentWash)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        Text(subtitle)
                            .font(.system(size: 11)).foregroundStyle(subtext)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity).padding(.leading, 12).contentShape(Rectangle())
            }
            .buttonStyle(LauncherButtonStyle(tint: foreground)).accessibilityLabel(title)
            .disabled(action == .video && state.moviePhase == .saving)
            Button { changeShortcut(action) } label: {
                Text(keyText).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 10).frame(minWidth: 55, minHeight: 30)
                    .background(RoundedRectangle(cornerRadius: 7).fill(primary ? foreground.opacity(0.11) : Color(nsColor: AppPalette.toolWell)))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(recording ? (primary ? Color(nsColor: AppPalette.onPrimaryAccent) : accent) : foreground.opacity(0.15)) }
            }
            .buttonStyle(LauncherButtonStyle(tint: foreground))
            .accessibilityLabel("Modifier le raccourci de « \(action.title) »")
            .accessibilityValue(keyText)
            .help("Modifier le raccourci « \(action.title) »")
            .padding(.trailing, 13)
        }
        .frame(height: 65).foregroundStyle(foreground)
        .background(RoundedRectangle(cornerRadius: 13).fill(primary ? Color(nsColor: AppPalette.primary) : Color(nsColor: AppPalette.surface)))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(primary ? foreground.opacity(0.12) : Color(nsColor: AppPalette.line)).allowsHitTesting(false) }
    }
}

final class Launcher: NSWindowController, NSWindowDelegate {
    private let shortcuts: LauncherShortcuts
    private let state = LauncherState()
    private var monitor: Any?
    var recording: CaptureAction? { state.recording }
    var onCapture: ((CaptureAction) -> Void)?
    var onHistory: (() -> Void)?
    var onScreenAccess: (() -> Void)?
    var onSettings: (() -> Void)?

    init(shortcuts: LauncherShortcuts) {
        self.shortcuts = shortcuts
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 468, height: CaptureAction.available.contains(.video) ? 425 : 352),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Katchik"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = AppPalette.paper
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let icon = Bundle.main.url(forResource: "Katchik", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        let content = LauncherContent(state: state, icon: icon ?? NSApp.applicationIconImage,
                                      capture: { [weak self] action in self?.startCapture(action) },
                                      changeShortcut: { [weak self] action in self?.changeShortcut(action) },
                                      history: { [weak self] in self?.onHistory?() },
                                      access: { [weak self] in self?.onScreenAccess?() },
                                      settings: { [weak self] in self?.onSettings?() })
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        refresh()
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showMoviePhase(_ phase: MoviePhase) { state.moviePhase = phase }

    func showScreenAccess(_ granted: Bool) {
        guard let window, state.granted != granted else { return }
        state.granted = granted
        let size = CGSize(width: 468, height: (granted ? 284 : 352) + (CaptureAction.available.contains(.video) ? 73 : 0))
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
        frame.origin = CGPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    func refresh() {
        state.shortcuts = Dictionary(uniqueKeysWithValues: CaptureAction.available.map { ($0, shortcuts.shortcut(for: $0).display) })
        let inactive = CaptureAction.available.filter { !shortcuts.isActive($0) }
        state.warning = recording == nil && !inactive.isEmpty
        if recording != nil { state.message = "Tapez la nouvelle combinaison. Échap pour annuler." }
        else if !inactive.isEmpty { state.message = "Raccourci indisponible pour « \(inactive.map(\.title).joined(separator: " » et « ")) ». Cliquez sur la combinaison." }
        else { state.message = "Cliquez sur une combinaison pour la modifier." }
    }

    private func startCapture(_ action: CaptureAction) {
        endRecording()
        onCapture?(action)
    }

    private func changeShortcut(_ action: CaptureAction) {
        let previous = recording
        endRecording()
        guard action != previous else { return }
        state.recording = action
        refresh()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            if event.isARepeat { return nil }
            if event.keyCode == 53 { self.endRecording() } else { self.receive(Shortcut(event: event)) }
            return nil
        }
    }

    func receive(_ shortcut: Shortcut) {
        guard let recording else { return }
        do {
            try shortcuts.set(shortcut, for: recording)
            endRecording()
        } catch {
            state.warning = true
            state.message = error.localizedDescription
        }
    }

    private func endRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        state.recording = nil
        refresh()
    }

    func windowDidResignKey(_ notification: Notification) { endRecording() }
}

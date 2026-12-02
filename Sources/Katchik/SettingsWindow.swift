import AppKit
import SwiftUI

struct SettingsSectionHeader: View {
    let title: String
    let symbol: String
    let detail: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(Color(nsColor: AppPalette.accent)).accessibilityHidden(true)
            Text(title).font(.system(size: 17, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(Color(nsColor: AppPalette.secondary))
        }
    }
}

enum SettingsDestination { case top, history }

struct KatchikSettingsView: View {
    let history: CaptureHistory
    let movie: MoviePreferences?
    let showHome: () -> Void
    let record: () -> Void
    var shortcut: String
    var movieBusy: Bool
    var destination: SettingsDestination
    var scrollRequest = UUID()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Color(nsColor: AppPalette.accent))
                    .frame(width: 40, height: 40)
                    .background(Color(nsColor: AppPalette.accentWash), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                Text("Réglages").font(.system(size: 26, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                HomeButton(action: showHome).buttonStyle(HeaderButtonStyle())
            }
            .padding(.horizontal, 20).padding(.top, 5).padding(.bottom, 12)

            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let movie {
                            card {
                                MovieSettingsView(preferences: movie, record: record, shortcut: shortcut, isBusy: movieBusy)
                            }
                        }
                        card { HistorySettingsView(history: history) }
                            .id(SettingsDestination.history)
                    }
                    .padding(.horizontal, 20).padding(.bottom, 16)
                    .id(SettingsDestination.top)
                }
                .onChange(of: scrollRequest, initial: true) { _, _ in
                    reader.scrollTo(destination, anchor: .top)
                }
            }
        }
        .foregroundStyle(Color(nsColor: AppPalette.text))
        .background(Color(nsColor: AppPalette.paper))
        .tint(Color(nsColor: AppPalette.accent))
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(nsColor: AppPalette.surface), in: shape)
            .overlay { shape.strokeBorder(Color(nsColor: AppPalette.line)).allowsHitTesting(false) }
    }
}

@MainActor final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private let host: NSHostingView<KatchikSettingsView>
    var onClose: (() -> Void)?

    init(view: KatchikSettingsView) {
        host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let height: CGFloat = view.movie == nil ? 305 : 605
        let availableHeight = NSScreen.main?.visibleFrame.height ?? height + 40
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 550, height: min(height, availableHeight - 40)),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Réglages · Katchik"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = AppPalette.paper
        window.contentMinSize = CGSize(width: 430, height: 245)
        window.isReleasedWhenClosed = false
        window.contentView = host
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    func focus(_ destination: SettingsDestination, shortcut: String) {
        var view = host.rootView
        view.destination = destination
        view.shortcut = shortcut
        view.scrollRequest = UUID()
        host.rootView = view
    }

    func updateMoviePhase(_ phase: MoviePhase) {
        host.rootView.movieBusy = phase != .idle
    }

    func windowWillClose(_ notification: Notification) { onClose?() }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

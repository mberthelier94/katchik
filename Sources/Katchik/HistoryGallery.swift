import AppKit
import SwiftUI

private struct CaptureThumbnail: View {
    let history: CaptureHistory
    let entry: CaptureRecord
    var pendingImage: CGImage?
    var awaitingArchive = false
    @State private var bitmap: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.clear
            if let bitmap = pendingImage ?? bitmap {
                Image(decorative: bitmap, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .padding(3)
            } else if failed || awaitingArchive {
                Image(systemName: entry.movie == nil ? "photo.badge.exclamationmark" : "film").foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let movie = entry.movie {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 9))
                    Text(movieTime(movie.duration)).monospacedDigit()
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.78), in: Capsule()).padding(5)
                .accessibilityHidden(true)
            }
        }
        .task(id: "\(entry.id)-\(entry.revision)") {
            guard pendingImage == nil, !awaitingArchive else { return }
            do {
                let result = try await history.thumbnail(for: entry)
                try Task.checkCancellation()
                bitmap = result
                failed = false
            } catch {
                if !Task.isCancelled { failed = true; bitmap = nil }
            }
        }
    }
}

private func captureLabel(_ entry: CaptureRecord) -> String {
    let date = entry.date.formatted(date: .abbreviated, time: .standard)
    if let movie = entry.movie { return "Vidéo du \(date), durée \(movieTime(movie.duration)), \(entry.width) × \(entry.height) pixels" }
    return "Capture du \(date), \(entry.width) × \(entry.height) pixels"
}

private extension CaptureRecord {
    var pinTitle: String { isPinned ? "Désépingler" : "Épingler" }
    var removalTitle: String { movie == nil ? "Placer la photo dans la corbeille" : "Placer la vidéo dans la corbeille" }
}

private struct ThumbnailHover: NSViewRepresentable {
    let changed: (Bool) -> Void

    final class TrackingView: NSView {
        var changed: ((Bool) -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                           owner: self, userInfo: nil))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }

    func makeNSView(context: Context) -> TrackingView { TrackingView(frame: .zero) }
    func updateNSView(_ view: TrackingView, context: Context) { view.changed = changed }
}

struct RecentCaptures: View {
    static let height: CGFloat = 117
    @ObservedObject var history: CaptureHistory
    let current: CaptureRecord
    let original: CGImage?
    let open: (CaptureRecord) -> Void
    let togglePin: (CaptureRecord) -> Void
    let remove: (CaptureRecord) -> Void
    let showHome: () -> Void
    let showAll: () -> Void
    @State private var hoveredID: String?

    var body: some View {
        let records = history.recent(including: current)
        let archived = history.entries.contains { $0.id == current.id }
        let minute: (CaptureRecord) -> Date = { Calendar.current.dateInterval(of: .minute, for: $0.date)?.start ?? $0.date }
        let counts = Dictionary(grouping: records, by: minute).mapValues(\.count)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Captures récentes").font(.subheadline.weight(.semibold))
                Spacer()
                HomeButton(action: showHome)
                    .buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(nsColor: AppPalette.accent))
                Button(action: showAll) {
                    HStack(spacing: 4) {
                        Text("Tout voir")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(nsColor: AppPalette.accent))
                    .padding(.horizontal, 4).frame(minHeight: 21)
                }
                .buttonStyle(.plain)
                    .accessibilityLabel("Voir tout l’historique")
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(records) { entry in
                            tile(entry, pending: entry.id == current.id && !archived,
                                 showsSeconds: (counts[minute(entry)] ?? 0) > 1)
                                .id(entry.id)
                        }
                    }
                    .padding(.bottom, 3)
                }
                .onChange(of: current.id, initial: true) { _, id in reader.scrollTo(id) }
            }
        }
        .environment(\.locale, Locale(identifier: "fr_FR"))
        .padding(.horizontal, 16).padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: AppPalette.paper))
        .overlay(alignment: .top) { Divider() }
    }

    private func tile(_ entry: CaptureRecord, pending: Bool, showsSeconds: Bool) -> some View {
        let selected = entry.id == current.id
        let hovered = hoveredID == entry.id
        return Button {
            if !selected { open(entry) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                CaptureThumbnail(history: history, entry: entry,
                                 pendingImage: pending ? original : nil, awaitingArchive: pending)
                    .id(pending)
                    .frame(width: 108, height: 56)
                    .background(Color(nsColor: AppPalette.surface))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color(nsColor: selected ? AppPalette.accent : AppPalette.line),
                                          lineWidth: selected ? 2 : 1)
                    }
                Text(entry.date, format: showsSeconds ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
                    .monospacedDigit().font(.caption2).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(captureLabel(entry))
        .accessibilityLabel(captureLabel(entry))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .topLeading) {
            if !pending && (hovered || entry.isPinned) {
                cornerButton(entry.pinTitle, symbol: entry.isPinned ? "pin.fill" : "pin") { togglePin(entry) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if !pending && hovered {
                cornerButton(entry.removalTitle, symbol: "xmark") { remove(entry) }
            }
        }
        .background {
            ThumbnailHover { inside in
                if inside { hoveredID = entry.id }
                else if hoveredID == entry.id { hoveredID = nil }
            }
            .accessibilityHidden(true)
        }
        .contextMenu {
            if !pending {
                Button(entry.pinTitle) { togglePin(entry) }
                Button(entry.removalTitle, role: .destructive) { remove(entry) }
            }
        }
    }

    private func cornerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 19, height: 19)
                .background(.black.opacity(0.78), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.35)) }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .padding(1)
    }
}

struct HistoryGallery: View {
    @ObservedObject var history: CaptureHistory
    let open: (CaptureRecord) -> Void
    let copy: (CaptureRecord) -> Void
    let reveal: (CaptureRecord) -> Void
    let togglePin: (CaptureRecord) -> Void
    let remove: (CaptureRecord) -> Void
    let importImages: () -> Void
    let showHome: () -> Void
    let showSettings: () -> Void
    var focusedCaptureID: String?
    var scrollRequest = UUID()
    private let columns = [GridItem(.adaptive(minimum: 156, maximum: 250), spacing: 14, alignment: .top)]
    private enum ScrollTarget: Hashable { case top }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                header(compact: false)
                header(compact: true)
            }
            .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 15)
            Rectangle().fill(Color(nsColor: AppPalette.line)).frame(height: 1).padding(.horizontal, 22)
            if let notice = history.loadNotice {
                noticeLabel(notice)
            }
            if let notice = history.limitNotice {
                noticeLabel(notice)
            }
            if history.entries.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(Color(nsColor: AppPalette.accent))
                        .frame(width: 56, height: 56)
                        .background(Color(nsColor: AppPalette.accentWash), in: RoundedRectangle(cornerRadius: 15))
                        .padding(.bottom, 5).accessibilityHidden(true)
                    Text("Aucune capture").font(.system(size: 19, weight: .bold, design: .rounded))
                    Text("Vos prochaines captures apparaîtront ici.")
                        .font(.callout).foregroundStyle(Color(nsColor: AppPalette.secondary))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                galleryGrid
            }
        }
        .foregroundStyle(Color(nsColor: AppPalette.text))
        .background(Color(nsColor: AppPalette.paper))
        .tint(Color(nsColor: AppPalette.accent))
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            if !compact {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color(nsColor: AppPalette.accent))
                    .frame(width: 46, height: 46)
                    .background(Color(nsColor: AppPalette.accentWash), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Historique")
                    .font(.system(size: compact ? 24 : 28, weight: .bold, design: .rounded)).tracking(-0.7)
                    .accessibilityAddTraits(.isHeader)
                if !history.entries.isEmpty {
                    Text(history.entries.count == 1 ? "1 capture" : "\(history.entries.count) captures")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color(nsColor: AppPalette.secondary))
                }
            }
            .fixedSize()
            Spacer(minLength: 4)
            HStack(spacing: 7) {
                HomeButton(action: showHome).buttonStyle(HeaderButtonStyle(prominent: true))
                Button(action: importImages) {
                    if compact { Image(systemName: "square.and.arrow.down") }
                    else { Label("Importer…", systemImage: "square.and.arrow.down") }
                }
                .accessibilityLabel("Importer des captures PNG")
                .help("Importer des captures PNG")
                Button(action: showSettings) { Image(systemName: "gearshape") }
                    .accessibilityLabel("Réglages de l’historique")
                    .help("Réglages de l’historique")
            }
            .buttonStyle(HeaderButtonStyle())
            .fixedSize()
        }
    }

    private func noticeLabel(_ notice: String) -> some View {
        Label(notice, systemImage: "exclamationmark.circle")
            .font(.callout).foregroundStyle(Color(nsColor: AppPalette.accent))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22).padding(.top, 8)
    }

    private var galleryGrid: some View {
        let pinned = history.entries.filter(\.isPinned)
        let groups = Dictionary(grouping: history.entries.filter { !$0.isPinned }) {
            Calendar.current.startOfDay(for: $0.date)
        }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    if !pinned.isEmpty {
                        Section {
                            ForEach(pinned) { entry in tile(entry) }
                        } header: {
                            sectionTitle("Épinglées", pinned: true)
                        }
                    }
                    ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                        Section {
                            ForEach(groups[day] ?? []) { entry in tile(entry) }
                        } header: {
                            sectionTitle(dayTitle(day))
                        }
                    }
                }
                .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 20)
                .id(ScrollTarget.top)
            }
            .onChange(of: scrollRequest, initial: true) { _, _ in
                if let focusedCaptureID { reader.scrollTo(focusedCaptureID) }
                else { reader.scrollTo(ScrollTarget.top, anchor: .top) }
            }
        }
    }

    private func sectionTitle(_ title: String, pinned: Bool = false) -> some View {
        HStack(spacing: 6) {
            if pinned { Image(systemName: "pin.fill").font(.system(size: 12)).accessibilityHidden(true) }
            Text(title).font(.system(size: 16, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(Color(nsColor: pinned ? AppPalette.accent : AppPalette.text))
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        .accessibilityAddTraits(.isHeader)
    }

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Aujourd’hui" }
        if Calendar.current.isDateInYesterday(date) { return "Hier" }
        return date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "fr_FR")))
    }

    private func tile(_ entry: CaptureRecord) -> some View {
        let focused = focusedCaptureID == entry.id
        let dateFormat: Date.FormatStyle = entry.isPinned
            ? .dateTime.day().month(.abbreviated).hour().minute()
            : .dateTime.hour().minute().second()
        let card = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button { open(entry) } label: {
            VStack(alignment: .leading, spacing: 0) {
                CaptureThumbnail(history: history, entry: entry)
                    .aspectRatio(1.75, contentMode: .fit)
                    .background(Color(nsColor: AppPalette.toolWell).opacity(0.65))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.date, format: dateFormat)
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    HStack(spacing: 4) {
                        Image(systemName: entry.movie == nil ? "photo" : "video")
                            .foregroundStyle(Color(nsColor: AppPalette.accent))
                        Text("\(entry.width) × \(entry.height) px")
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: AppPalette.secondary))
                }
                .lineLimit(1).minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10).padding(.trailing, 38).padding(.vertical, 8)
            }
            .background(Color(nsColor: AppPalette.surface))
            .clipShape(card)
            .overlay {
                card.strokeBorder(Color(nsColor: focused ? AppPalette.accent : AppPalette.line), lineWidth: focused ? 2 : 1)
            }
            .contentShape(card)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(captureLabel(entry))
        .accessibilityAddTraits(focused ? .isSelected : [])
        .help(entry.movie == nil ? "Ouvrir la capture dans l’éditeur" : "Lire et découper la vidéo dans Katchik")
        .overlay(alignment: .bottomTrailing) {
            Menu {
                actions(for: entry)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(nsColor: AppPalette.secondary))
                    .frame(width: 28, height: 26)
                    .background(Color(nsColor: AppPalette.paper), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Actions de la capture")
            .accessibilityLabel("Actions · \(captureLabel(entry))")
            .padding(.trailing, 7).padding(.bottom, 9)
        }
        .contextMenu { actions(for: entry) }
        .id(entry.id)
    }

    @ViewBuilder private func actions(for entry: CaptureRecord) -> some View {
        Button(entry.movie == nil ? "Ouvrir dans l’éditeur" : "Lire la vidéo") { open(entry) }
        Button(entry.movie == nil ? "Copier l’image" : "Copier le fichier vidéo") { copy(entry) }
        Button("Afficher dans le Finder", systemImage: "folder") { reveal(entry) }
        Button(entry.pinTitle, systemImage: entry.isPinned ? "pin.slash" : "pin") { togglePin(entry) }
        Divider()
        Button(entry.removalTitle, role: .destructive) { remove(entry) }
    }
}

final class HistoryWindow: NSWindowController {
    private let host: NSHostingView<HistoryGallery>

    init(gallery: HistoryGallery) {
        host = NSHostingView(rootView: gallery)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 500),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Historique · Katchik"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = AppPalette.paper
        window.contentMinSize = CGSize(width: 380, height: 270)
        window.isReleasedWhenClosed = false
        window.contentView = host
        super.init(window: window)
        window.center()
        window.setFrameAutosaveName("DeclicHistory")
    }

    func focusCapture(_ id: String?) {
        var view = host.rootView
        view.focusedCaptureID = id
        view.scrollRequest = UUID()
        host.rootView = view
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

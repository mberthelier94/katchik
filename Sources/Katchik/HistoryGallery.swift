import AppKit
import SwiftUI

private struct CaptureThumbnail: View {
    let history: CaptureHistory
    let entry: CaptureRecord
    var selected = false
    var pendingImage: CGImage?
    var awaitingArchive = false
    @State private var bitmap: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: AppPalette.surface))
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
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected ? Color(nsColor: AppPalette.accent) : Color(nsColor: AppPalette.line),
                              lineWidth: selected ? 2 : 1)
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

struct RecentCaptures: View {
    static let height: CGFloat = 117
    @ObservedObject var history: CaptureHistory
    let current: CaptureRecord
    let original: CGImage?
    let open: (CaptureRecord) -> Void
    let showAll: () -> Void

    var body: some View {
        let records = history.recent(including: current)
        let archived = history.entries.contains { $0.id == current.id }
        let minute: (CaptureRecord) -> Date = { Calendar.current.dateInterval(of: .minute, for: $0.date)?.start ?? $0.date }
        let counts = Dictionary(grouping: records, by: minute).mapValues(\.count)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Captures récentes").font(.subheadline.weight(.semibold))
                Spacer()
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
                            let selected = entry.id == current.id
                            let pending = selected && !archived
                            Button {
                                if !selected { open(entry) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    CaptureThumbnail(history: history, entry: entry, selected: selected,
                                                     pendingImage: pending ? original : nil, awaitingArchive: pending)
                                        .id(pending)
                                        .frame(width: 108, height: 56)
                                    HStack(spacing: 4) {
                                        let seconds = (counts[minute(entry)] ?? 0) > 1
                                        Text(entry.date, format: seconds ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
                                            .monospacedDigit()
                                        if selected { Text("· En cours").fontWeight(.semibold).foregroundStyle(Color(nsColor: AppPalette.accent)) }
                                    }
                                    .font(.caption2).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .id(entry.id)
                            .buttonStyle(.plain)
                            .help(captureLabel(entry))
                            .accessibilityLabel(captureLabel(entry))
                            .accessibilityAddTraits(selected ? .isSelected : [])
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
}

struct HistoryGallery: View {
    @ObservedObject var history: CaptureHistory
    let open: (CaptureRecord) -> Void
    let copy: (CaptureRecord) -> Void
    let reveal: (CaptureRecord) -> Void
    let togglePin: (CaptureRecord) -> Void
    let remove: (CaptureRecord) -> Void
    let importImages: () -> Void
    let showSettings: () -> Void
    var focusedCaptureID: String?
    var scrollRequest = UUID()
    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)]
    private enum ScrollTarget: Hashable { case top }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(history.entries.count == 1 ? "1 capture" : "\(history.entries.count) captures")
                    .font(.headline)
                Spacer()
                Button(action: importImages) { Label("Importer…", systemImage: "square.and.arrow.down") }
                    .help("Ajouter des captures PNG existantes")
                Button(action: showSettings) { Label("Réglages…", systemImage: "gearshape") }
                    .help("Ouvrir les réglages de l’historique")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            if let notice = history.loadNotice {
                Text(notice).foregroundStyle(.secondary).padding(8)
            }
            if let notice = history.limitNotice {
                Text(notice).foregroundStyle(.secondary).padding(8)
            }
            if history.entries.isEmpty {
                ContentUnavailableView("Aucune capture", systemImage: "photo.on.rectangle.angled",
                                       description: Text("Vos prochaines captures apparaîtront ici."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                galleryGrid
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }

    private var galleryGrid: some View {
        let pinned = history.entries.filter(\.isPinned)
        let groups = Dictionary(grouping: history.entries.filter { !$0.isPinned }) {
            Calendar.current.startOfDay(for: $0.date)
        }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    if !pinned.isEmpty {
                        Section {
                            ForEach(pinned) { entry in tile(entry) }
                        } header: {
                            sectionTitle { Label("Épinglées", systemImage: "pin.fill") }
                        }
                    }
                    ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                        Section {
                            ForEach(groups[day] ?? []) { entry in tile(entry) }
                        } header: {
                            sectionTitle { Text(dayTitle(day)) }
                        }
                    }
                }
                .padding(20)
                .id(ScrollTarget.top)
            }
            .onChange(of: scrollRequest, initial: true) { _, _ in
                if let focusedCaptureID { reader.scrollTo(focusedCaptureID) }
                else { reader.scrollTo(ScrollTarget.top, anchor: .top) }
            }
        }
    }

    private func sectionTitle<Title: View>(@ViewBuilder title: () -> Title) -> some View {
        title().font(.title3.weight(.semibold))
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
        return Button { open(entry) } label: {
            VStack(alignment: .leading, spacing: 5) {
                CaptureThumbnail(history: history, entry: entry, selected: focused).aspectRatio(1.65, contentMode: .fit)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.date, format: dateFormat).font(.headline).monospacedDigit().lineLimit(1)
                    Text("\(entry.width) × \(entry.height) px").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.trailing, 32)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(captureLabel(entry))
        .accessibilityAddTraits(focused ? .isSelected : [])
        .help(entry.movie == nil ? "Ouvrir la capture dans l’éditeur" : "Lire et découper la vidéo dans Katchik")
        .overlay(alignment: .bottomTrailing) {
            Menu {
                actions(for: entry)
            } label: {
                Label("Actions de la capture", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Actions de la capture")
            .accessibilityLabel("Actions · \(captureLabel(entry))")
            .padding(.bottom, 4)
        }
        .contextMenu { actions(for: entry) }
        .id(entry.id)
    }

    @ViewBuilder private func actions(for entry: CaptureRecord) -> some View {
        Button(entry.movie == nil ? "Ouvrir dans l’éditeur" : "Lire la vidéo") { open(entry) }
        Button(entry.movie == nil ? "Copier l’image" : "Copier le fichier vidéo") { copy(entry) }
        Button("Afficher dans le Finder", systemImage: "folder") { reveal(entry) }
        Button(entry.isPinned ? "Désépingler" : "Épingler", systemImage: entry.isPinned ? "pin.slash" : "pin") { togglePin(entry) }
        Divider()
        Button(entry.movie == nil ? "Placer dans la corbeille" : "Retirer de l’historique", role: .destructive) { remove(entry) }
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

import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct MovieReference: Codable, Equatable {
    let exportedURL: URL
    let bookmark: Data?
    let duration: TimeInterval

    init(url: URL, duration: TimeInterval) {
        exportedURL = url
        self.duration = duration
        bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: [.fileIdentifierKey], relativeTo: nil)
    }

    func fileURL() throws -> URL {
        guard let url = try existingFileURL() else { throw MovieError.missingFile }
        return url
    }

    fileprivate func existingFileURL() throws -> URL? {
        do {
            var stale = false
            let url = try bookmark.map {
                try URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
            } ?? exportedURL
            guard url.isFileURL else { throw MovieError.changedFile }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileIdentifierKey, .creationDateKey, .volumeUUIDStringKey]
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, ["mp4", "mov"].contains(url.pathExtension.lowercased()) else {
                throw MovieError.changedFile
            }
            // A stale bookmark can resolve to a replacement at the old path. Older bookmarks include
            // the creation date and volume even though they did not explicitly store the file identifier.
            if let bookmark, stale {
                guard let saved = NSURL.resourceValues(forKeys: Array(keys), fromBookmarkData: bookmark) else { throw MovieError.changedFile }
                if let volume = saved[.volumeUUIDStringKey] as? String, volume != values.volumeUUIDString { throw MovieError.changedFile }
                if let id = saved[.fileIdentifierKey] as? UInt64 {
                    guard values.fileIdentifier == id else { throw MovieError.changedFile }
                } else {
                    guard let created = saved[.creationDateKey] as? Date, created == values.creationDate else { throw MovieError.changedFile }
                }
            }
            return url
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    @MainActor static func copyFile(at url: URL, to pasteboard: NSPasteboard) throws {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw MovieError.missingFile }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([url as NSURL]) else { throw KatchikError.clipboard }
    }
}

struct CaptureRecord: Codable, Identifiable, Equatable {
    let id: String
    let date: Date
    let width: Int
    let height: Int
    var revision = UUID()
    var movie: MovieReference?
    var pinnedAt: Date?
    var title: String?
    // These are derived from edits.json, the same atomic write that saves the image edits.
    var annotationText = ""
    var cropRect: CGRect?
    private enum CodingKeys: String, CodingKey { case id, date, width, height, revision, movie, pinnedAt, title }

    var displayTitle: String? { title ?? movie?.exportedURL.deletingPathExtension().lastPathComponent }
    var displayWidth: Int { cropRect.map { Int($0.width) } ?? width }
    var displayHeight: Int { cropRect.map { Int($0.height) } ?? height }

    var isPinned: Bool { pinnedAt != nil }

    init(image: CGImage, date: Date = Date(), id: String = UUID().uuidString) {
        self.id = id
        self.date = date
        width = image.width
        height = image.height
    }

    init(movie: MovieReference, width: Int, height: Int, date: Date) {
        id = UUID().uuidString
        self.date = date
        self.width = width
        self.height = height
        self.movie = movie
    }

    static func readMovie(at url: URL, date: Date) async throws -> Self {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MovieError.empty }
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, size.width > 0, size.height > 0 else { throw MovieError.empty }
        return Self(movie: MovieReference(url: url, duration: duration), width: Int(size.width), height: Int(size.height), date: date)
    }
}

private struct StoredColor: Codable {
    let red, green, blue, alpha: CGFloat

    init(_ color: CGColor) throws {
        guard let rgb = NSColor(cgColor: color)?.usingColorSpace(.extendedSRGB) else { throw KatchikError.image }
        (red, green, blue, alpha) = (rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent)
    }

    var color: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!, components: [red, green, blue, alpha])!
    }
}

private enum StoredAnnotation: Codable {
    case outline(DrawingTool, CGRect, StoredColor, CGFloat)
    case text(String, CGPoint, StoredColor, CGFloat)
    case formattedText(String, CGPoint, StoredColor, TextFormat)
    case arrow(CGPoint, CGPoint, StoredColor, CGFloat)
    case blur(CGRect, radius: CGFloat?)
    case highlighter([CGPoint], StoredColor, CGFloat, opacity: CGFloat?)
    case step(CGPoint, StoredColor, CGFloat, numberColor: StoredColor?)

    init(_ item: Annotation) throws {
        switch item {
        case let .outline(tool, rect, color, width): self = try .outline(tool, rect, StoredColor(color), width)
        case let .text(value, point, color, format): self = try .formattedText(value, point, StoredColor(color), format)
        case let .arrow(tail, tip, color, width): self = try .arrow(tail, tip, StoredColor(color), width)
        case let .blur(rect, radius): self = .blur(rect, radius: radius)
        case let .highlighter(points, color, width, opacity):
            self = try .highlighter(points, StoredColor(color), width, opacity: opacity)
        case let .step(point, color, diameter, ink):
            self = try .step(point, StoredColor(color), diameter, numberColor: ink.map(StoredColor.init))
        }
    }

    var annotation: Annotation {
        switch self {
        case let .outline(tool, rect, color, width): return .outline(tool, rect, color.color, width)
        case let .text(value, point, color, size): return .text(value, point, color.color, size)
        case let .formattedText(value, point, color, format): return .text(value, point, color.color, format)
        case let .arrow(tail, tip, color, width): return .arrow(tail, tip, color.color, width)
        case let .blur(rect, radius): return .blur(rect, radius: radius)
        case let .highlighter(points, color, width, opacity):
            return .highlighter(points, color.color, width, opacity: opacity ?? Annotation.defaultHighlightOpacity)
        case let .step(point, color, diameter, ink): return .step(point, color.color, diameter, numberColor: ink?.color)
        }
    }
}

extension Annotation: Codable {
    init(from decoder: Decoder) throws { self = try StoredAnnotation(from: decoder).annotation }
    func encode(to encoder: Encoder) throws { try StoredAnnotation(self).encode(to: encoder) }
}

private struct StoredEdits: Codable {
    var annotations: [Annotation] = []
    var cropRect: CGRect?
    var captionLinks: [StepCaption]?
    var searchText: String?
    var undoStack: [AnnotationEdit]?
    var redoStack: [AnnotationEdit]?
    // Older files kept the removed annotations in the order they were undone.
    var undone: [Annotation]?

    func document(image: CGImage) -> ImageDocument {
        let legacy = undone ?? []
        let redo = redoStack ?? legacy.enumerated().map {
            AnnotationEdit(index: annotations.count + legacy.count - 1 - $0.offset, before: nil, after: $0.element)
        }
        return ImageDocument(image, annotations: annotations, undoStack: undoStack, redoStack: redo,
                             cropRect: cropRect, captionLinks: captionLinks ?? [])
    }

    private static func data(in folder: URL) throws -> Data? {
        do {
            return try Data(contentsOf: folder.appendingPathComponent("edits.json"))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func read(from folder: URL) throws -> Self {
        try data(in: folder).map { try JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    static func text(in annotations: [Annotation], crop: CGRect?) -> String {
        annotations.compactMap { annotation -> String? in
            guard case let .text(value, _, _, _) = annotation,
                  crop.map({ $0.intersects(annotation.bounds) }) ?? true else { return nil }
            return value
        }.joined(separator: "\n")
    }

    static func summarize(_ record: inout CaptureRecord, in folder: URL) throws {
        struct Summary: Decodable { let cropRect: CGRect?; let searchText: String? }
        struct LegacyLayers: Decodable { let annotations: [Annotation] }
        guard record.movie == nil, let bytes = try data(in: folder) else { return }
        let decoder = JSONDecoder()
        let summary = try decoder.decode(Summary.self, from: bytes)
        let bounds = CGRect(x: 0, y: 0, width: record.width, height: record.height)
        let crop = summary.cropRect?.integral.intersection(bounds)
        record.cropRect = crop?.isEmpty == false ? crop : nil
        record.annotationText = try summary.searchText ?? text(in: decoder.decode(LegacyLayers.self, from: bytes).annotations,
                                                              crop: record.cropRect)
    }

    static func visibleAnnotations(in folder: URL) throws -> [Annotation] {
        struct Layers: Decodable { let annotations: [Annotation] }
        return try data(in: folder).map { try JSONDecoder().decode(Layers.self, from: $0).annotations } ?? []
    }
}

private func readImage(at url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw KatchikError.image }
    return image
}

private actor HistoryPreviews {
    private let cache = NSCache<NSString, CGImage>()

    init() { cache.totalCostLimit = 16 * 1024 * 1024 }

    func image(for record: CaptureRecord, in folder: URL) throws -> CGImage {
        try Task.checkCancellation()
        let key = "\(record.id)-\(record.revision)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let full = CGRect(x: 0, y: 0, width: record.width, height: record.height)
        let crop = record.cropRect ?? full
        let ratio = min(1, 360 / max(crop.width, crop.height))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Int(ceil(max(full.width, full.height) * ratio)),
                                        kCGImageSourceShouldCacheImmediately: true]
        let filename = record.movie == nil ? "original.png" : "preview.png"
        guard let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(filename) as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw KatchikError.image }
        let annotations = record.movie == nil ? try StoredEdits.visibleAnnotations(in: folder) : []
        var image = small
        if !annotations.isEmpty || crop != full {
            let width = max(1, Int((crop.width * ratio).rounded()))
            let height = max(1, Int((crop.height * ratio).rounded()))
            let ctx = try imageContext(width: width, height: height, colorSpace: small.colorSpace)
            ctx.scaleBy(x: CGFloat(width) / crop.width, y: CGFloat(height) / crop.height)
            ctx.translateBy(x: -crop.minX, y: -crop.minY)
            let renderer = AnnotationRenderer(small, size: CGSize(width: record.width, height: record.height))
            guard renderer.draw(annotations, in: ctx), let rendered = ctx.makeImage() else { throw KatchikError.image }
            image = rendered
        }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

enum HistoryMediaFilter: String, CaseIterable {
    case all = "Tout", photos = "Photos", videos = "Vidéos"

    func results(in entries: [CaptureRecord], matching query: String) -> [CaptureRecord] {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        return entries.filter { record in
            guard self == .all || (self == .photos) == (record.movie == nil) else { return false }
            guard !words.isEmpty else { return true }
            let content = [record.displayTitle, record.movie?.exportedURL.lastPathComponent, record.annotationText]
                .compactMap { $0 }.joined(separator: "\n")
            return words.allSatisfy { content.localizedStandardContains(String($0)) }
        }
    }
}

struct HistoryLimitChange {
    let maximum: Int?
    let removals: [CaptureRecord]

    var videoCount: Int { removals.filter { $0.movie != nil }.count }
    var photoCount: Int { removals.count - videoCount }
    var pinnedCount: Int { removals.filter(\.isPinned).count }
}

private enum HistoryLimitError: LocalizedError {
    case invalid
    case removalFailed(Int, Error)

    var errorDescription: String? {
        switch self {
        case .invalid:
            return "Saisissez un nombre entier supérieur à zéro."
        case let .removalFailed(removed, error):
            let count = removed > 1 ? "\(removed) captures retirées" : "\(removed) capture retirée"
            return "Nettoyage interrompu. \(count). \(error.localizedDescription)"
        }
    }
}

@MainActor final class CaptureHistory: ObservableObject {
    static let defaultMaximum = 200
    private static let maximumKey = "historyMaximum"
    private static let confirmDeletionKey = "confirmCaptureDeletion"

    @Published private(set) var entries: [CaptureRecord] = []
    @Published private(set) var loadNotice: String?
    @Published private(set) var limitNotice: String?
    @Published private(set) var maximum: Int?
    @Published var confirmsManualDeletion: Bool {
        didSet { defaults.set(confirmsManualDeletion, forKey: Self.confirmDeletionKey) }
    }
    var onTrim: ((Set<String>) -> Void)?
    private let root: URL
    private let defaults: UserDefaults
    private let trashItem: (URL) throws -> URL?
    private let previews = HistoryPreviews()
    private var loaded = false

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "fr.lumafr.declic/Captures"),
         defaults: UserDefaults = .standard,
         trashItem: @escaping (URL) throws -> URL? = { url in
             var relation = FileManager.URLRelationship.other
             try? FileManager.default.getRelationship(&relation, of: .trashDirectory, in: .userDomainMask, toItemAt: url)
             if relation == .contains { return nil }
             var destination: NSURL?
             try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
             return destination as URL?
         }) {
        root = directory
        self.defaults = defaults
        self.trashItem = trashItem
        confirmsManualDeletion = defaults.object(forKey: Self.confirmDeletionKey) as? Bool ?? true
        let saved = defaults.object(forKey: Self.maximumKey) as? Int ?? Self.defaultMaximum
        maximum = saved == 0 ? nil : (saved > 0 ? saved : Self.defaultMaximum)
    }

    func load() throws {
        guard !loaded else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: .skipsHiddenFiles)
        var records: [CaptureRecord] = []
        var unreadable = 0
        for folder in folders where try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            do {
                let record = try Self.metadata(in: folder)
                guard record.id == folder.lastPathComponent, record.width > 0, record.height > 0
                else { throw KatchikError.image }
                records.append(record)
            } catch { unreadable += 1 }
        }
        entries = records.sorted(by: Self.newestFirst)
        loadNotice = unreadable > 0 ? "Éléments illisibles dans l’historique (\(unreadable))." : nil
        loaded = true
    }

    nonisolated private static func metadata(in folder: URL) throws -> CaptureRecord {
        var record = try JSONDecoder().decode(CaptureRecord.self, from: Data(contentsOf: folder.appendingPathComponent("capture.json")))
        // An unreadable annotation file must not hide an otherwise valid capture from the gallery.
        try? StoredEdits.summarize(&record, in: folder)
        return record
    }

    nonisolated private static func newestFirst(_ a: CaptureRecord, _ b: CaptureRecord) -> Bool {
        a.date == b.date ? a.id > b.id : a.date > b.date
    }

    func recent(including current: CaptureRecord) -> [CaptureRecord] {
        let latest = Array(entries.prefix(12))
        if latest.contains(where: { $0.id == current.id }) { return latest }
        // Keep the current capture visible while it is being archived or when browsing an older one.
        let active = entries.first { $0.id == current.id } ?? current
        return (Array(latest.prefix(11)) + [active]).sorted(by: Self.newestFirst)
    }

    // Publish a complete entry with a single rename. A partial write is never visible to the gallery.
    nonisolated private static func write(_ record: CaptureRecord, png: Data?, into root: URL) throws {
        let fm = FileManager.default
        let stage = root.appendingPathComponent(".\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { if fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
        if let png {
            try png.write(to: stage.appendingPathComponent(record.movie == nil ? "original.png" : "preview.png"))
        }
        try JSONEncoder().encode(record).write(to: stage.appendingPathComponent("capture.json"))
        try fm.moveItem(at: stage, to: root.appendingPathComponent(record.id))
    }

    private func include(_ record: CaptureRecord) -> Bool {
        guard !entries.contains(where: { $0.id == record.id }) else { return false }
        let index = entries.firstIndex { Self.newestFirst(record, $0) } ?? entries.endIndex
        entries.insert(record, at: index)
        return true
    }

    func archive(_ record: CaptureRecord, document: ImageDocument, png: Data? = nil) async throws {
        try load()
        let image = document.original
        let root = self.root
        try await Task.detached(priority: .userInitiated) {
            try Self.write(record, png: png ?? ImageOutput.encoded(image), into: root)
        }.value
        let added = include(record)
        defer { if added { enforceMaximum() } }
        // The editor can already be in use while a large original is being written.
        if document.canUndo || document.canRedo { try saveEdits(document, for: record) }
    }

    @discardableResult func archiveMovie(at url: URL, date: Date) async throws -> CaptureRecord {
        let record = try await CaptureRecord.readMovie(at: url, date: date)
        try await archiveMovie(record, at: url)
        return record
    }

    func archiveMovie(_ record: CaptureRecord, at url: URL) async throws {
        try load()
        let root = self.root
        try await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 360, height: 360)
            generator.appliesPreferredTrackTransform = true
            let poster = try? await generator.image(at: .zero).image
            let png = poster.flatMap { try? ImageOutput.encoded($0) }
            try Self.write(record, png: png, into: root)
        }.value
        if include(record) { enforceMaximum() }
    }

    func saveEdits(_ document: ImageDocument, for record: CaptureRecord) throws {
        guard let i = entries.firstIndex(where: { $0.id == record.id }) else { return }
        let crop = document.cropRect == document.bounds ? nil : document.cropRect
        let text = StoredEdits.text(in: document.annotations, crop: crop)
        let state = StoredEdits(annotations: document.annotations, cropRect: crop, captionLinks: document.captionLinks,
                                searchText: text, undoStack: document.undoStack, redoStack: document.redoStack)
        let url = root.appendingPathComponent(record.id).appendingPathComponent("edits.json")
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        var updated = entries[i]
        updated.cropRect = crop
        updated.annotationText = text
        updated.revision = UUID()
        entries[i] = updated
    }

    func document(for record: CaptureRecord) throws -> ImageDocument {
        guard record.movie == nil else { throw KatchikError.image }
        let folder = root.appendingPathComponent(record.id)
        let edits = try StoredEdits.read(from: folder)
        return try edits.document(image: readImage(at: fileURL(for: record)))
    }

    func fileURL(for record: CaptureRecord) throws -> URL {
        if let movie = record.movie { return try movie.fileURL() }
        let url = root.appendingPathComponent(record.id).appendingPathComponent("original.png")
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return url
    }

    func togglePin(for record: CaptureRecord) throws {
        guard let index = entries.firstIndex(where: { $0.id == record.id }) else { return }
        var updated = entries[index]
        updated.pinnedAt = updated.isPinned ? nil : Date()
        try storeMetadata(updated, at: index)
    }

    func setTitle(_ title: String, for record: CaptureRecord) throws {
        guard let index = entries.firstIndex(where: { $0.id == record.id }) else { return }
        var updated = entries[index]
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.title = trimmed.isEmpty ? nil : trimmed
        try storeMetadata(updated, at: index)
    }

    private func storeMetadata(_ updated: CaptureRecord, at index: Int) throws {
        let url = root.appendingPathComponent(updated.id).appendingPathComponent("capture.json")
        try JSONEncoder().encode(updated).write(to: url, options: .atomic)
        entries[index] = updated
    }

    func thumbnail(for record: CaptureRecord) async throws -> CGImage {
        try await previews.image(for: record, in: root.appendingPathComponent(record.id))
    }

    @discardableResult func importPNG(at url: URL) async throws -> CaptureRecord {
        try load()
        let root = self.root
        let record = try await Task.detached(priority: .userInitiated) {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(source) == UTType.png.identifier as CFString,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw KatchikError.image }
            let id = "png-" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let date = try url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            var record = CaptureRecord(image: image, date: date.creationDate ?? date.contentModificationDate ?? Date(), id: id)
            record.title = url.deletingPathExtension().lastPathComponent
            let folder = root.appendingPathComponent(id)
            if FileManager.default.fileExists(atPath: folder.path) { return try Self.metadata(in: folder) }
            do { try Self.write(record, png: bytes, into: root) }
            catch {
                // Another import of the same PNG may have completed the rename first.
                if let existing = try? Self.metadata(in: folder), existing.id == id { return existing }
                throw error
            }
            return record
        }.value
        if include(record) { enforceMaximum() }
        return record
    }

    func moveToTrash(_ record: CaptureRecord) throws {
        guard let archived = entries.first(where: { $0.id == record.id }) else { return }
        try trash([archived])
    }

    func planLimit(_ maximum: Int?) throws -> HistoryLimitChange {
        if let maximum, maximum < 1 { throw HistoryLimitError.invalid }
        try load()
        return HistoryLimitChange(maximum: maximum, removals: oldestAbove(maximum))
    }

    /// Validate the reviewed list before deleting anything. Captures can arrive while a sheet is open.
    func applyLimit(_ reviewed: HistoryLimitChange) throws -> Bool {
        let current = try planLimit(reviewed.maximum)
        guard reviewed.removals.map(\.id) == current.removals.map(\.id),
              reviewed.pinnedCount == current.pinnedCount else { return false }
        try trim(current.removals)
        maximum = current.maximum
        defaults.set(current.maximum ?? 0, forKey: Self.maximumKey)
        limitNotice = nil
        return true
    }

    private func oldestAbove(_ maximum: Int?) -> [CaptureRecord] {
        guard let maximum, entries.count > maximum else { return [] }
        return Array(entries.suffix(entries.count - maximum).reversed())
    }

    private func enforceMaximum() {
        do {
            try trim(oldestAbove(maximum))
            if limitNotice != nil { limitNotice = nil }
        } catch {
            limitNotice = "La limite d’historique n’a pas pu être appliquée. \(error.localizedDescription)"
        }
    }

    private func trim(_ records: [CaptureRecord]) throws {
        let before = entries.count
        do { try trash(records, didRemove: onTrim) }
        catch { throw HistoryLimitError.removalFailed(before - entries.count, error) }
    }

    private func trash(_ records: [CaptureRecord], didRemove: ((Set<String>) -> Void)? = nil) throws {
        var removed: Set<String> = []
        defer {
            if !removed.isEmpty {
                entries.removeAll { removed.contains($0.id) }
                didRemove?(removed)
            }
        }
        for record in records {
            let folder = root.appendingPathComponent(record.id)
            let movieURL = try record.movie?.existingFileURL()
            let trashedMovie = try movieURL.flatMap(trashIfPresent)
            do { _ = try trashIfPresent(folder) }
            catch {
                // Keep the entry playable and retryable if moving its archive fails.
                if let trashedMovie, let movieURL { try FileManager.default.moveItem(at: trashedMovie, to: movieURL) }
                throw error
            }
            removed.insert(record.id)
        }
    }

    private func trashIfPresent(_ url: URL) throws -> URL? {
        do { return try trashItem(url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }
}

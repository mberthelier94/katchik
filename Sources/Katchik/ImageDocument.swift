import AppKit
import ImageIO
import UniformTypeIdentifiers

enum KatchikError: LocalizedError {
    case image, clipboard, display

    var errorDescription: String? {
        switch self {
        case .image: return "L’image n’a pas pu être préparée."
        case .clipboard: return "Le presse-papiers n’a pas pu recevoir l’image."
        case .display: return "L’écran sélectionné a été déconnecté. Relancez la capture."
        }
    }
}

enum DrawingTool: Int, CaseIterable, Codable {
    // Keep the existing raw values for archived captures.
    case text = 0, rectangle, oval, selection, arrow, blur, highlighter, step, crop

    static let toolbarOrder: [Self] = [.selection, .text, .arrow, .rectangle, .oval, .highlighter, .blur, .step, .crop]

    var title: String {
        switch self {
        case .text: return "Texte"
        case .rectangle: return "Rectangle"
        case .oval: return "Ovale"
        case .selection: return "Sélection"
        case .arrow: return "Flèche"
        case .blur: return "Flou"
        case .highlighter: return "Surligneur"
        case .step: return "Étape"
        case .crop: return "Recadrer"
        }
    }

    var symbol: String {
        switch self {
        case .text: return "textformat"
        case .rectangle: return "rectangle"
        case .oval: return "oval"
        case .selection: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .blur: return "drop.halffull"
        case .highlighter: return "highlighter"
        case .step: return "1.circle"
        case .crop: return "crop"
        }
    }
}

struct LayerChange: Codable {
    let index: Int
    let before: Annotation?
    let after: Annotation?

    var inverse: Self { Self(index: index, before: after, after: before) }
}

struct StepCaption: Codable, Equatable {
    let step: Int
    let caption: Int
}

struct EditValue<Value: Codable>: Codable {
    let before: Value
    let after: Value
    var inverse: Self { Self(before: after, after: before) }
}

struct AnnotationEdit: Codable {
    var layers: [LayerChange]
    var links: EditValue<[StepCaption]>?
    var crop: EditValue<CGRect>?

    init(layers: [LayerChange] = [], links: EditValue<[StepCaption]>? = nil, crop: EditValue<CGRect>? = nil) {
        self.layers = layers
        self.links = links
        self.crop = crop
    }

    init(index: Int, before: Annotation?, after: Annotation?) {
        self.init(layers: [LayerChange(index: index, before: before, after: after)])
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.layers) {
            layers = try values.decode([LayerChange].self, forKey: .layers)
            links = try values.decodeIfPresent(EditValue<[StepCaption]>.self, forKey: .links)
            crop = try values.decodeIfPresent(EditValue<CGRect>.self, forKey: .crop)
        } else {
            // Previous versions stored a single layer change directly in the undo stack.
            layers = [try LayerChange(from: decoder)]
        }
    }

    var inverse: Self {
        Self(layers: layers.reversed().map(\.inverse), links: links?.inverse, crop: crop?.inverse)
    }
}

final class ImageDocument {
    let original: CGImage
    private let renderer: AnnotationRenderer
    private(set) var annotations: [Annotation]
    private(set) var captionLinks: [StepCaption]
    private(set) var cropRect: CGRect
    private(set) var undoStack: [AnnotationEdit]
    private(set) var redoStack: [AnnotationEdit]
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var onChange: ((AnnotationEdit) -> Void)?

    init(_ image: CGImage, annotations: [Annotation] = [], undoStack: [AnnotationEdit]? = nil,
         redoStack: [AnnotationEdit] = [], cropRect: CGRect? = nil, captionLinks: [StepCaption] = []) {
        original = image
        renderer = AnnotationRenderer(image)
        self.annotations = annotations
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = cropRect?.integral.intersection(full) ?? full
        self.cropRect = crop.isEmpty ? full : crop
        self.captionLinks = captionLinks.filter {
            annotations.indices.contains($0.step) && annotations[$0.step].tool == .step &&
                annotations.indices.contains($0.caption) && annotations[$0.caption].tool == .text
        }
        self.undoStack = undoStack ?? annotations.enumerated().map { AnnotationEdit(index: $0.offset, before: nil, after: $0.element) }
        self.redoStack = redoStack
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: original.width, height: original.height) }

    func setCrop(_ rect: CGRect) {
        let next = rect.standardized.integral.intersection(bounds)
        guard !next.isEmpty, next != cropRect else { return }
        commit(AnnotationEdit(crop: EditValue(before: cropRect, after: next)))
    }

    func link(at index: Int) -> StepCaption? { captionLinks.first { $0.step == index || $0.caption == index } }

    func attachCaption(_ pair: StepCaption) {
        guard annotations.indices.contains(pair.step), annotations[pair.step].tool == .step,
              annotations.indices.contains(pair.caption), annotations[pair.caption].tool == .text,
              link(at: pair.step) == nil, link(at: pair.caption) == nil else { return }
        commit(AnnotationEdit(links: EditValue(before: captionLinks, after: captionLinks + [pair])))
    }

    func detachCaption(at index: Int) {
        guard let link = link(at: index) else { return }
        commit(AnnotationEdit(links: EditValue(before: captionLinks, after: captionLinks.filter { $0 != link })))
    }

    func append(_ annotation: Annotation, captionFor step: Int? = nil) {
        var edit = AnnotationEdit(index: annotations.count, before: nil, after: annotation)
        if let step, annotations.indices.contains(step), annotations[step].tool == .step,
           annotation.tool == .text, link(at: step) == nil {
            edit.links = EditValue(before: captionLinks, after: captionLinks + [StepCaption(step: step, caption: annotations.count)])
        }
        commit(edit)
    }

    func movement(of selection: IndexSet, dx: CGFloat, dy: CGFloat, in area: CGRect) -> [LayerChange] {
        var indices = selection
        for link in captionLinks where selection.contains(link.step) || selection.contains(link.caption) {
            indices.insert(link.step)
            indices.insert(link.caption)
        }
        let group = indices.reduce(CGRect.null) { $0.union(annotations[$1].bounds) }
        guard !group.isNull else { return [] }
        // An annotation can already cross a cropped edge. Start from its current position without snapping it.
        let x = min(max(dx, min(0, area.minX - group.minX)), max(0, area.maxX - group.maxX))
        let y = min(max(dy, min(0, area.minY - group.minY)), max(0, area.maxY - group.maxY))
        guard x != 0 || y != 0 else { return [] }
        return indices.map { LayerChange(index: $0, before: annotations[$0], after: annotations[$0].offset(dx: x, dy: y)) }
    }

    func commitMovement(_ changes: [LayerChange]) {
        if !changes.isEmpty { commit(AnnotationEdit(layers: changes)) }
    }

    private func companionChange(at index: Int, to item: Annotation) -> LayerChange? {
        guard let link = link(at: index), index == link.step else { return nil }
        let old = annotations[index].bounds, next = item.bounds
        let other = link.caption
        let otherItem = annotations[other]
        let right = otherItem.bounds.midX >= old.midX
        let dx = right ? next.maxX - old.maxX : next.minX - old.minX
        let dy = next.midY - old.midY
        guard dx != 0 || dy != 0 else { return nil }
        return LayerChange(index: other, before: otherItem, after: otherItem.offset(dx: dx, dy: dy).keptInside(bounds))
    }

    func replace(at index: Int, with annotation: Annotation) {
        guard annotations.indices.contains(index), annotations[index] != annotation else { return }
        var edit = AnnotationEdit(index: index, before: annotations[index], after: annotation)
        if let companion = companionChange(at: index, to: annotation) { edit.layers.append(companion) }
        commit(edit)
    }

    func remove(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        remove(at: IndexSet(integer: index))
    }

    func remove(at indices: IndexSet) {
        guard !indices.isEmpty else { return }
        var removed = indices
        for link in captionLinks where indices.contains(link.step) { removed.insert(link.caption) }
        let layers = removed.reversed().map { LayerChange(index: $0, before: annotations[$0], after: nil) }
        func remap(_ i: Int) -> Int { i - removed.count(in: 0..<i) }
        let remaining = captionLinks.compactMap { link -> StepCaption? in
            guard !removed.contains(link.step), !removed.contains(link.caption) else { return nil }
            return StepCaption(step: remap(link.step), caption: remap(link.caption))
        }
        let updated = remaining == captionLinks ? nil : EditValue(before: captionLinks, after: remaining)
        commit(AnnotationEdit(layers: layers, links: updated))
    }

    private func commit(_ edit: AnnotationEdit) {
        guard apply(edit) else { return }
        undoStack.append(edit)
        redoStack.removeAll()
        onChange?(edit)
    }

    private func apply(_ edit: AnnotationEdit) -> Bool {
        var next = annotations
        for change in edit.layers {
            switch (change.before, change.after) {
            case let (nil, item?):
                guard (0...next.count).contains(change.index) else { return false }
                next.insert(item, at: change.index)
            case let (_?, item?):
                guard next.indices.contains(change.index) else { return false }
                next[change.index] = item
            case (_?, nil):
                guard next.indices.contains(change.index) else { return false }
                next.remove(at: change.index)
            case (nil, nil): return false
            }
        }
        if let crop = edit.crop {
            let rect = crop.after.integral.intersection(bounds)
            guard !rect.isEmpty else { return false }
            cropRect = rect
        }
        annotations = next
        if let links = edit.links { captionLinks = links.after }
        return true
    }

    func undo() {
        guard let edit = undoStack.last, apply(edit.inverse) else { return }
        redoStack.append(undoStack.removeLast())
        onChange?(edit.inverse)
    }

    func redo() {
        guard let edit = redoStack.last, apply(edit) else { return }
        undoStack.append(redoStack.removeLast())
        onChange?(edit)
    }

    @discardableResult
    func draw(in context: CGContext, replacing index: Int? = nil, with preview: Annotation? = nil,
              movement: [LayerChange] = []) -> Bool {
        var layers = annotations
        for change in movement { if let item = change.after { layers[change.index] = item } }
        if let index, layers.indices.contains(index) {
            if let preview {
                layers[index] = preview
                if let change = companionChange(at: index, to: preview), let other = change.after {
                    layers[change.index] = other
                }
            } else { layers.remove(at: index) }
        } else if let preview { layers.append(preview) }
        return renderer.draw(layers, in: context)
    }

    func rendered() throws -> CGImage {
        if annotations.isEmpty {
            if cropRect == bounds { return original }
            let topLeft = CGRect(x: cropRect.minX, y: bounds.maxY - cropRect.maxY, width: cropRect.width, height: cropRect.height)
            guard let image = original.cropping(to: topLeft) else { throw KatchikError.image }
            return image
        }
        let context = try imageContext(width: Int(cropRect.width), height: Int(cropRect.height), colorSpace: original.colorSpace)
        context.translateBy(x: -cropRect.minX, y: -cropRect.minY)
        guard draw(in: context), let output = context.makeImage() else { throw KatchikError.image }
        return output
    }
}

func imageContext(width: Int, height: Int, colorSpace: CGColorSpace?) throws -> CGContext {
    let space = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw KatchikError.image }
    return context
}

enum ImageOutput {
    static func downloadsDirectory() throws -> URL {
        try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    static func encoded(_ image: CGImage, as type: UTType = .png) throws -> Data {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil)
        else { throw KatchikError.image }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw KatchikError.image }
        return buffer as Data
    }

    @discardableResult
    @MainActor static func copy(_ image: CGImage, to pasteboard: NSPasteboard = .general) throws -> Data {
        let item = NSPasteboardItem()
        // Supply both formats so native Mac apps and browser-based editors can paste directly.
        let png = try encoded(image)
        let tiff = try encoded(image, as: .tiff)
        guard item.setData(png, forType: .png), item.setData(tiff, forType: .tiff) else { throw KatchikError.clipboard }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw KatchikError.clipboard }
        return png
    }

    static func save(_ image: CGImage, into directory: URL, at date: Date = Date()) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = "Capture \(formatter.string(from: date))"
        let png = try encoded(image)
        var index = 1
        while true {
            let name = index == 1 ? stem : "\(stem) (\(index))"
            let file = directory.appendingPathComponent(name).appendingPathExtension("png")
            do {
                try png.write(to: file, options: .withoutOverwriting)
                return file
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                index += 1
            }
        }
    }
}

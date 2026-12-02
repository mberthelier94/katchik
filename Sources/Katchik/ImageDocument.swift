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
    case text = 0, rectangle, oval, selection, arrow, blur, highlighter, step

    static let toolbarOrder: [Self] = [.selection, .text, .arrow, .rectangle, .oval, .highlighter, .blur, .step]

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
        }
    }
}

struct AnnotationEdit: Codable {
    let index: Int
    let before: Annotation?
    let after: Annotation?

    var inverse: Self { Self(index: index, before: after, after: before) }
}

final class ImageDocument {
    let original: CGImage
    private let renderer: AnnotationRenderer
    private(set) var annotations: [Annotation]
    private(set) var undoStack: [AnnotationEdit]
    private(set) var redoStack: [AnnotationEdit]
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var onChange: ((AnnotationEdit) -> Void)?

    init(_ image: CGImage, annotations: [Annotation] = [], undoStack: [AnnotationEdit]? = nil,
         redoStack: [AnnotationEdit] = []) {
        original = image
        renderer = AnnotationRenderer(image)
        self.annotations = annotations
        self.undoStack = undoStack ?? annotations.enumerated().map { AnnotationEdit(index: $0.offset, before: nil, after: $0.element) }
        self.redoStack = redoStack
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: original.width, height: original.height) }

    func append(_ annotation: Annotation) {
        commit(AnnotationEdit(index: annotations.count, before: nil, after: annotation))
    }

    func replace(at index: Int, with annotation: Annotation) {
        guard annotations.indices.contains(index), annotations[index] != annotation else { return }
        commit(AnnotationEdit(index: index, before: annotations[index], after: annotation))
    }

    func remove(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        commit(AnnotationEdit(index: index, before: annotations[index], after: nil))
    }

    private func commit(_ edit: AnnotationEdit) {
        guard apply(edit) else { return }
        undoStack.append(edit)
        redoStack.removeAll()
        onChange?(edit)
    }

    private func apply(_ edit: AnnotationEdit) -> Bool {
        switch (edit.before, edit.after) {
        case let (nil, item?):
            guard (0...annotations.count).contains(edit.index) else { return false }
            annotations.insert(item, at: edit.index)
        case let (_?, item?):
            guard annotations.indices.contains(edit.index) else { return false }
            annotations[edit.index] = item
        case (_?, nil):
            guard annotations.indices.contains(edit.index) else { return false }
            annotations.remove(at: edit.index)
        case (nil, nil): return false
        }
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
    func draw(in context: CGContext, replacing index: Int? = nil, with preview: Annotation? = nil) -> Bool {
        var layers = annotations
        if let index, layers.indices.contains(index) {
            if let preview { layers[index] = preview }
            else { layers.remove(at: index) }
        } else if let preview {
            layers.append(preview)
        }
        return renderer.draw(layers, in: context)
    }

    func rendered() throws -> CGImage {
        guard !annotations.isEmpty else { return original }
        let context = try imageContext(width: original.width, height: original.height, colorSpace: original.colorSpace)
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

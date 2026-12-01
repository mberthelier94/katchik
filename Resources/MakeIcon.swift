import Foundation
import ImageIO
import UniformTypeIdentifiers

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let source = CGImageSourceCreateWithURL(input as CFURL, nil) else {
    fatalError("L’illustration de Katchik est illisible.")
}
for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: size * density
        ]
        let suffix = density == 2 ? "@2x" : ""
        let url = folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Création de l’icône impossible.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Écriture de l’icône impossible.") }
    }
}

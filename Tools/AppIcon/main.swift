import SwiftUI
import AppKit

// Renders AppIcon at every size macOS wants into the .iconset folder given as the argument.
@MainActor func write<V: View>(_ view: V, canvas: CGFloat = 1024, size: Int, to url: URL) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = CGFloat(size) / canvas
    guard let cg = renderer.cgImage else { return }
    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
}

MainActor.assumeIsolated {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        write(AppIcon(), size: base, to: dir.appendingPathComponent("icon_\(base)x\(base).png"))
        write(AppIcon(), size: base * 2, to: dir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    // The tile-less sticker for the collapsed floating icon (second argument).
    if CommandLine.arguments.count > 2 {
        write(Sticker(), canvas: 720, size: 256, to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
}

import AppKit
import SwiftUI

/// The small floating Tackie icon the note collapses into when you click "−".
/// Click it to open the note again, drag it to move it, right-click for more.
final class IconPanel: NSPanel {
    static let size = NSSize(width: 78, height: 78)

    let hitView = IconHitView()

    init(store: Store) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false                       // the SwiftUI view draws its own
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .floating

        let container = NSView(frame: NSRect(origin: .zero, size: Self.size))
        let host = NSHostingView(rootView: CollapsedIconView(store: store))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        hitView.frame = container.bounds
        hitView.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.addSubview(hitView)          // on top, so it gets every click
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Tells a click from a drag: a click opens the note, a drag moves the icon.
final class IconHitView: NSView {
    var onClick: () -> Void = {}
    var contextMenu: NSMenu?

    private var start: NSPoint?
    private var origin: NSPoint?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        origin = window?.frame.origin
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let origin, let window else { return }
        let p = NSEvent.mouseLocation
        let dx = p.x - start.x, dy = p.y - start.y
        if !dragged && hypot(dx, dy) < 3 { return }       // tiny wobble still counts as a click
        dragged = true
        window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if start != nil && !dragged { onClick() }
        start = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu }
}

struct CollapsedIconView: View {
    @ObservedObject var store: Store

    private var openCount: Int { store.items.filter { !$0.done }.count }
    private var hasOverdue: Bool {
        let now = Date()
        return store.items.contains { !$0.done && ($0.due.map { $0 < now } ?? false) }
    }

    /// Just the smiling note and its tack, no app-icon tile (Resources/Sticker.png).
    private static let sticker = NSImage(named: "Sticker") ?? NSApp.applicationIconImage!

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(nsImage: Self.sticker)
                .resizable()
                .frame(width: 66, height: 66)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if openCount > 0 {
                Text("\(openCount)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 19, minHeight: 19)
                    .background(Capsule().fill(hasOverdue ? Color.red : Color.accentColor))
                    .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                    .padding(.top, 4)
                    .padding(.trailing, 1)
            }
        }
        .frame(width: IconPanel.size.width, height: IconPanel.size.height)
        .help("Open Tackie (drag to move)")
    }
}

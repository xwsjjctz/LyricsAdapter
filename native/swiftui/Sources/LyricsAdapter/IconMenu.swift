// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension RoundedRectangle {
    static func artworkIcon(edge: CGFloat) -> Self {
        Self(cornerRadius: edge * 0.23, style: .continuous)
    }
}

private extension NSImage {
    // NSMenuItem shows the image directly, outside SwiftUI's clipShape.
    func menuIcon(edge: CGFloat) -> NSImage {
        let target = NSSize(width: edge, height: edge)
        guard !isTemplate, size.width > 0, size.height > 0 else {
            let symbol = copy() as? NSImage
            symbol?.size = target
            return symbol ?? self
        }
        let side = min(size.width, size.height)
        let crop = NSRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        let clip = RoundedRectangle.artworkIcon(edge: edge).path(in: NSRect(origin: .zero, size: target)).cgPath
        return NSImage(size: target, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(clip)
            context.clip()
            self.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
            return true
        }
    }
}

struct IconMenuEntry {
    let title: String
    let image: NSImage
    let selected: Bool
    let run: () -> Void
}

// SwiftUI can drop Label images in a text-style menu. Supply both the image
// and check state to AppKit while keeping the SwiftUI trigger accessible.
struct IconMenu<Label: View>: View {
    let entries: () -> [IconMenuEntry]
    @ViewBuilder let label: () -> Label
    @State private var anchor = Anchor()

    var body: some View {
        Button { anchor.show(entries()) } label: { label() }
            .buttonStyle(.plain)
            .background(MenuPosition(anchor: anchor))
    }

    private struct MenuPosition: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }

    @MainActor private final class Anchor: NSObject {
        weak var view: NSView?
        private var actions: [() -> Void] = []

        func show(_ entries: [IconMenuEntry]) {
            guard let view else { return }
            let menu = NSMenu()
            actions = entries.map(\.run)
            defer { actions.removeAll() }
            for (index, entry) in entries.enumerated() {
                let item = menu.addItem(withTitle: entry.title, action: #selector(selectItem(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.state = entry.selected ? .on : .off
                item.image = entry.image.menuIcon(edge: 18)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: view)
        }

        @objc private func selectItem(_ item: NSMenuItem) {
            if actions.indices.contains(item.tag) { actions[item.tag]() }
        }
    }
}

// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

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
                let image = entry.image.copy() as? NSImage
                image?.size = NSSize(width: 18, height: 18)
                item.image = image
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: view)
        }

        @objc private func selectItem(_ item: NSMenuItem) {
            if actions.indices.contains(item.tag) { actions[item.tag]() }
        }
    }
}

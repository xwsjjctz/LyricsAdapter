// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Inactive macOS windows can still be visible. Track the actual host window,
/// not the key window, so playback keeps animating alongside other apps.
struct MelismaVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.report = { visible = $0 }
        return view
    }

    func updateNSView(_ nsView: Observer, context: Context) {}

    final class Observer: NSView {
        var report: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(updateVisibility),
                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            updateVisibility()
        }

        @objc private func updateVisibility() {
            // viewDidMoveToWindow may run during a SwiftUI update.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.report?(self.window?.occlusionState.contains(.visible) == true)
            }
        }
    }
}

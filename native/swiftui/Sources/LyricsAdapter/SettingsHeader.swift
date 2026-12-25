// SPDX-License-Identifier: GPL-3.0-only
// Adapted from nativeSettings.mm (refreshNav, fitNav, Badged) and nativeSettingsModel.ts.
import SwiftUI

enum SettingsSection: Int, CaseIterable {
    case general, plugins, cloud, experimental

    var tab: String { ["通用", "插件", "云端", "实验性"][rawValue] }
    var title: String { ["通用", "插件", "云端曲库", "实验性功能"][rawValue] }
    var symbol: String { ["slider.horizontal.3", "puzzlepiece.extension", "cloud", "flask"][rawValue] }

    static func visible(at offset: CGFloat, bottom: CGFloat, headings: [Self: CGFloat]) -> Self {
        if offset > 0 && bottom <= 2 { return .experimental }
        return allCases.last { (headings[$0] ?? .infinity) <= offset + 48 } ?? .general
    }
}

/// Picker(.segmented) uses a rectangular value selector, not AppKit's tab bezel.
struct SettingsHeader: NSViewRepresentable {
    let width: CGFloat
    let selected: SettingsSection
    let unsaved: Bool
    let select: (SettingsSection) -> Void
    let close: () -> Void

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Header, context: Context) -> CGSize? {
        CGSize(width: width, height: 50)
    }

    func makeNSView(context: Context) -> Header { Header(frame: .zero) }

    func updateNSView(_ view: Header, context: Context) {
        view.select = select
        view.close = close
        view.update(width: width, unsaved: unsaved)
        view.nav.selectedSegment = selected.rawValue
    }

    final class Header: NSView {
        let nav = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
        var select: ((SettingsSection) -> Void)?
        var close: (() -> Void)?
        private var configuration: (width: CGFloat, unsaved: Bool)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let button = NSButton(image: Self.symbol("xmark", size: 12, weight: .semibold) ?? NSImage(),
                                  target: self, action: #selector(dismissPanel))
            button.setAccessibilityLabel("关闭设置")
            button.refusesFirstResponder = true
            button.imagePosition = .imageOnly
            nav.refusesFirstResponder = true
            nav.segmentStyle = .automatic
            nav.segmentDistribution = .fit
            nav.segmentCount = SettingsSection.allCases.count
            nav.controlSize = .large
            nav.target = self
            nav.action = #selector(navigate)
            nav.setAccessibilityLabel("设置")
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                button.bezelStyle = .glass
                button.borderShape = .circle
                nav.borderShape = .capsule
            }
            #endif
            #if compiler(>=6.4)
            if #available(macOS 27, *) { nav.role = .tabs }
            #endif
            for child in [button, nav] as [NSView] {
                child.translatesAutoresizingMaskIntoConstraints = false
                addSubview(child)
            }
            let center = nav.centerXAnchor.constraint(equalTo: centerXAnchor)
            center.priority = .defaultLow
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: 28), button.heightAnchor.constraint(equalToConstant: 28),
                nav.centerYAnchor.constraint(equalTo: centerYAnchor), center,
                nav.leadingAnchor.constraint(greaterThanOrEqualTo: button.trailingAnchor, constant: 10),
                nav.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
            ])
        }

        required init?(coder: NSCoder) { nil }

        @objc private func dismissPanel() { close?() }
        @objc private func navigate() {
            if let section = SettingsSection(rawValue: nav.selectedSegment) { select?(section) }
        }

        func update(width: CGFloat, unsaved: Bool) {
            guard configuration?.width != width || configuration?.unsaved != unsaved else { return }
            configuration = (width, unsaved)
            let font = nav.font ?? NSFont.systemFont(ofSize: 13)
            let sections = SettingsSection.allCases
            for section in sections {
                let segment = section.rawValue
                let icon = width < 520 ? nil : Self.symbol(section.symbol, size: 13, weight: .medium)
                nav.setLabel(section.tab, forSegment: segment)
                nav.setImage(unsaved && section == .cloud ? badge(icon) : icon, forSegment: segment)
                nav.setImageScaling(.scaleNone, forSegment: segment)
                let glyph = nav.image(forSegment: segment).map { $0.size.width + 4 } ?? 0
                let text = (section.tab as NSString).size(withAttributes: [.font: font]).width
                nav.setWidth(ceil(text + glyph + 28), forSegment: segment)
            }
            nav.invalidateIntrinsicContentSize()
            let overflow = nav.intrinsicContentSize.width - (width - 62)
            if overflow > 0 {
                let shrink = min(24, 2 * ceil(overflow / CGFloat(2 * sections.count)))
                for i in sections.indices { nav.setWidth(nav.width(forSegment: i) - shrink, forSegment: i) }
                nav.invalidateIntrinsicContentSize()
            }
        }

        private static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: weight))
        }

        private func badge(_ icon: NSImage?) -> NSImage {
            let image = NSImage(size: icon?.size ?? NSSize(width: 6, height: 6), flipped: false) { rect in
                let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
                icon?.draw(in: rect)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.setFill()
                NSBezierPath(ovalIn: dot).fill()
                return true
            }
            image.accessibilityDescription = "有未保存的更改"
            image.isTemplate = true
            return image
        }
    }
}

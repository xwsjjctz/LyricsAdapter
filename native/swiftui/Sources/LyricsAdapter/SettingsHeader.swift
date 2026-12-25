// SPDX-License-Identifier: GPL-3.0-only
// Adapted from nativeSettings.mm (refreshNav, fitNav, Badged) and nativeSettingsModel.ts.
import SwiftUI

enum SettingsSection: Int, CaseIterable {
    case general, shortcuts, plugins, cloud, experimental

    var tab: String { tab(for: L10n.currentLanguageSnapshot()) }

    func tab(for language: AppLanguage) -> String {
        switch self {
        case .general: L10n.string("settings.general", language: language)
        case .shortcuts: L10n.string("settings.shortcuts", language: language)
        case .plugins: L10n.string("settings.plugins", language: language)
        case .cloud: L10n.string("settings.cloud", language: language)
        case .experimental: L10n.string("settings.experimental", language: language)
        }
    }

    var title: String { title(for: L10n.currentLanguageSnapshot()) }

    func title(for language: AppLanguage) -> String {
        switch self {
        case .general: L10n.string("settings.general", language: language)
        case .shortcuts: L10n.string("settings.shortcuts", language: language)
        case .plugins: L10n.string("settings.plugins", language: language)
        case .cloud: L10n.string("settings.cloud.title", language: language)
        case .experimental: L10n.string("settings.experimental.title", language: language)
        }
    }
    var symbol: String { ["slider.horizontal.3", "keyboard", "puzzlepiece.extension", "cloud", "flask"][rawValue] }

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
    var language: AppLanguage = .system
    let select: (SettingsSection) -> Void
    let close: () -> Void

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Header, context: Context) -> CGSize? {
        CGSize(width: width, height: 50)
    }

    func makeNSView(context: Context) -> Header { Header(frame: .zero) }

    func updateNSView(_ view: Header, context: Context) {
        view.select = select
        view.close = close
        view.update(width: width, unsaved: unsaved, language: language)
        view.nav.selectedSegment = selected.rawValue
    }

    final class Header: NSView {
        private let button = NSButton()
        let nav = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
        var select: ((SettingsSection) -> Void)?
        var close: (() -> Void)?
        private var configuration: (width: CGFloat, unsaved: Bool, language: AppLanguage)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            button.image = Self.symbol("xmark", size: 12, weight: .semibold) ?? NSImage()
            button.target = self
            button.action = #selector(dismissPanel)
            button.setAccessibilityLabel(L10n.string("settings.close"))
            button.refusesFirstResponder = true
            button.imagePosition = .imageOnly
            nav.refusesFirstResponder = true
            nav.segmentStyle = .automatic
            nav.segmentDistribution = .fit
            nav.segmentCount = SettingsSection.allCases.count
            nav.controlSize = .large
            nav.target = self
            nav.action = #selector(navigate)
            nav.setAccessibilityLabel(L10n.string("settings.title"))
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
                nav.leadingAnchor.constraint(greaterThanOrEqualTo: button.trailingAnchor, constant: 8),
                nav.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
            ])
        }

        required init?(coder: NSCoder) { nil }

        @objc private func dismissPanel() { close?() }
        @objc private func navigate() {
            if let section = SettingsSection(rawValue: nav.selectedSegment) { select?(section) }
        }

        func update(width: CGFloat, unsaved: Bool, language: AppLanguage) {
            guard configuration?.width != width || configuration?.unsaved != unsaved
                    || configuration?.language != language else { return }
            configuration = (width, unsaved, language)
            button.setAccessibilityLabel(L10n.string("settings.close", language: language))
            nav.setAccessibilityLabel(L10n.string("settings.title", language: language))

            let sections = SettingsSection.allCases
            let available = max(160, width - 58)
            let textFont = NSFont.systemFont(ofSize: 12.5)
            let textPadding: CGFloat = 18
            let dotAllowance: CGFloat = 10

            let textWidths: [CGFloat] = sections.map { section in
                let label = section.tab(for: language)
                let text = (label as NSString).size(withAttributes: [.font: textFont]).width
                let badgeExtra = (unsaved && section == .cloud) ? dotAllowance : 0
                return ceil(text + badgeExtra + textPadding)
            }
            let naturalTextTotal = textWidths.reduce(0, +)

            if naturalTextTotal > available {
                applyIconOnly(sections: sections, available: available, unsaved: unsaved, language: language)
                return
            }

            if width >= 560 {
                let iconTextFont = NSFont.systemFont(ofSize: 13)
                let iconTextPadding: CGFloat = 22
                nav.font = iconTextFont
                var fitsWithIcons = true
                var iconWidths: [CGFloat] = []
                iconWidths.reserveCapacity(sections.count)
                for section in sections {
                    let segment = section.rawValue
                    let label = section.tab(for: language)
                    let icon = Self.symbol(section.symbol, size: 13, weight: .medium)
                    nav.setLabel(label, forSegment: segment)
                    nav.setImage(unsaved && section == .cloud ? badge(icon, language: language) : icon, forSegment: segment)
                    nav.setImageScaling(.scaleNone, forSegment: segment)
                    nav.setToolTip(nil, forSegment: segment)
                    let glyph = nav.image(forSegment: segment).map { $0.size.width + 4 } ?? 0
                    let text = (label as NSString).size(withAttributes: [.font: iconTextFont]).width
                    let natural = ceil(text + glyph + iconTextPadding)
                    iconWidths.append(natural)
                    nav.setWidth(natural, forSegment: segment)
                }
                nav.invalidateIntrinsicContentSize()
                if iconWidths.reduce(0, +) > available || nav.intrinsicContentSize.width > available {
                    fitsWithIcons = false
                }
                if fitsWithIcons { return }
            }

            nav.font = textFont
            for (index, section) in sections.enumerated() {
                let segment = section.rawValue
                let label = section.tab(for: language)
                nav.setLabel(label, forSegment: segment)
                nav.setImage(unsaved && section == .cloud ? badge(nil, language: language) : nil, forSegment: segment)
                nav.setImageScaling(.scaleNone, forSegment: segment)
                nav.setToolTip(nil, forSegment: segment)
                nav.setWidth(textWidths[index], forSegment: segment)
            }
            nav.invalidateIntrinsicContentSize()
            if nav.intrinsicContentSize.width > available {
                applyIconOnly(sections: sections, available: available, unsaved: unsaved, language: language)
            }
        }

        private func applyIconOnly(
            sections: [SettingsSection],
            available: CGFloat,
            unsaved: Bool,
            language: AppLanguage
        ) {
            let count = CGFloat(sections.count)
            let targetWidth = floor(min(54, available / count))
            for section in sections {
                let segment = section.rawValue
                let tabName = section.tab(for: language)
                let icon = Self.symbol(section.symbol, size: 14, weight: .medium, accessibilityDescription: tabName)
                let image: NSImage?
                if unsaved && section == .cloud {
                    let description = "\(tabName), \(L10n.string("settings.unsavedChanges", language: language))"
                    image = badge(icon, language: language, accessibilityDescription: description)
                } else {
                    image = icon
                }
                nav.setLabel("", forSegment: segment)
                nav.setImage(image, forSegment: segment)
                nav.setImageScaling(.scaleNone, forSegment: segment)
                nav.setToolTip(nil, forSegment: segment)
                nav.setWidth(targetWidth, forSegment: segment)
            }
            nav.invalidateIntrinsicContentSize()
            let chrome = max(0, nav.intrinsicContentSize.width - targetWidth * count)
            let clampedWidth = max(24, floor(min(54, (available - chrome) / count)))
            if clampedWidth < targetWidth {
                for section in sections {
                    nav.setWidth(clampedWidth, forSegment: section.rawValue)
                }
                nav.invalidateIntrinsicContentSize()
            }
        }

        private static func symbol(
            _ name: String,
            size: CGFloat,
            weight: NSFont.Weight,
            accessibilityDescription: String? = nil
        ) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
                .withSymbolConfiguration(.init(pointSize: size, weight: weight))
        }

        private func badge(
            _ icon: NSImage?,
            language: AppLanguage,
            accessibilityDescription: String? = nil
        ) -> NSImage {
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
            image.accessibilityDescription = accessibilityDescription
                ?? L10n.string("settings.unsavedChanges", language: language)
            image.isTemplate = true
            return image
        }
    }
}

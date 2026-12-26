// SPDX-License-Identifier: GPL-3.0-only
// Adapted from src/index.css, src/styles/{ui,libraryList}.css and macTitleBarLayout.ts.
import SwiftUI

/// The window determines orientation, but column breakpoints and sleeve sizes
/// are container queries on the remaining song pane, not the full window.
struct LibraryListLayout {
    let window: CGSize
    var landscape: Bool { window.width > window.height }
    var sidebar: CGFloat { landscape ? min(232, max(160, window.width * 0.19)) : 0 }
    var pane: CGFloat { max(0, window.width - sidebar) }
    var widePortrait: Bool { !landscape && pane >= 900 }
    var portraitHeader: CGFloat { min(340, max(260, pane * 0.28)) }
    var inset: CGFloat { landscape ? min(36, max(0, pane * 0.04 - 22)) : 0 }
    var sleeve: CGFloat { min(88, max(52, min(pane * 0.076, window.height * 0.11))) }
    var titleSize: CGFloat {
        landscape ? min(34, max(22, min(pane * 0.032, window.height * 0.046)))
                  : widePortrait ? 26 : min(32, max(24, pane * 0.0675))
    }
    var titleBar: CGFloat {
        if #available(macOS 26, *) { return 36 }
        return 38
    }
    var separateAlbum: Bool { landscape && pane >= 640 }
    var separateArtist: Bool { landscape && pane >= 880 }
    var narrow: Bool { pane <= 480 }
    var durationWidth: CGFloat { narrow ? 52 : 72 }
    var columnGap: CGFloat { narrow ? 8 : 16 }
    static let maxListWidth: CGFloat = 1200

    func locateInset(banner: Bool) -> CGFloat {
        let margin = banner && landscape ? max(0, pane - Self.maxListWidth) / 2 + inset : 0
        return margin + Self.gutter + Self.rowPadding + durationWidth
    }

    static let rowHeight: CGFloat = 53
    static let gutter: CGFloat = 14
    static let rowPadding: CGFloat = 8
    static let cover: CGFloat = 40
    static let coverGap: CGFloat = 12
    static let titleOffset = cover + coverGap
}

/// The default list has its own neutral surface and system-blue playing band.
/// The wall and batch selection still use the app's pink accent.
struct LibraryColors {
    let dark: Bool
    private var ink: Color { dark ? .white : .black }
    var surface: Color { dark ? Color(white: 30/255) : .white }
    var title: Color {
        dark ? Color(red: 245/255, green: 245/255, blue: 247/255)
             : Color(red: 29/255, green: 29/255, blue: 31/255)
    }
    var secondary: Color { ink.opacity(dark ? 0.55 : 0.50) }
    var muted: Color { ink.opacity(0.42) }
    var divider: Color { ink.opacity(0.08) }
    var hover: Color { ink.opacity(dark ? 0.05 : 0.04) }
    var accent: Color {
        dark ? Color(red: 10/255, green: 132/255, blue: 1)
             : Color(red: 0, green: 122/255, blue: 1)
    }
    var sidebarSelection: Color { accent.opacity(dark ? 0.20 : 0.12) }
}

extension EnvironmentValues {
    @Entry var libraryColors = LibraryColors(dark: true)
}

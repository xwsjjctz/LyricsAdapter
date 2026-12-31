// SPDX-License-Identifier: GPL-3.0-only
// AppKit glass and highlight adapted from legacy/electron/native/macos-statusbar-native/src/
// {playerControlbar,focusGlass,nativePalette,nativeSettings,playlistSwitcher}.mm.
import SwiftUI

enum PlayerGlassStyle {
    case playback, focus, panel, switcher, overlay

    var clear: Bool { self == .focus || self == .switcher }
    var highlight: Bool { self == .playback || self == .focus }

    func tint(dark: Bool) -> NSColor {
        let alpha: CGFloat
        switch self {
        case .focus: return NSColor(white: 0, alpha: 0.035)
        case .panel: alpha = dark ? 0.36 : 0.42
        default: alpha = 0.30
        }
        return NSColor(white: dark ? 0 : 1, alpha: alpha)
    }
}

#if compiler(>=6.2)
@available(macOS 26, *)
private struct AppKitGlass: NSViewRepresentable {
    let style: PlayerGlassStyle
    let radius: CGFloat
    let dark: Bool
    let tint: NSColor?

    func makeNSView(context: Context) -> NSGlassEffectView {
        let glass = NSGlassEffectView()
        glass.contentView = NSView()
        return glass
    }

    func updateNSView(_ view: NSGlassEffectView, context: Context) {
        view.style = style.clear ? .clear : .regular
        view.cornerRadius = radius
        view.tintColor = tint ?? style.tint(dark: dark)
    }
}
#endif

private struct PlayerGlass: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let radius: CGFloat
    let style: PlayerGlassStyle
    let tint: NSColor?
    let chromeOpacity: Double
    let active: Bool
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .background {
                if active {
                    surface
                        .shadow(color: .black.opacity((style == .panel ? 0.26 : 0.24) * chromeOpacity),
                                radius: style == .panel ? 24 : style == .playback ? 16 : 12,
                                y: style == .panel ? 12 : style == .playback ? 6 : 4)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay {
                if active && style.highlight {
                    shape.inset(by: 0.5).strokeBorder(LinearGradient(stops: [
                        .init(color: .white.opacity(0.24), location: 0),
                        .init(color: .white.opacity(0.08), location: 0.34),
                        .init(color: .white.opacity(0.015), location: 0.63),
                        .init(color: .black.opacity(0.06), location: 1)
                    ], startPoint: .top, endPoint: .bottom), lineWidth: 0.6)
                    .opacity((opaque ? 0.35 : 1) * chromeOpacity).allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder private var surface: some View {
        if opaque {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                AppKitGlass(style: style, radius: radius, dark: scheme == .dark, tint: tint)
                    .background {
                        if style == .switcher { shape.fill(.thinMaterial) }
                    }
            } else {
                fallback
            }
            #else
            fallback
            #endif
        }
    }

    private var fallback: some View {
        shape.fill(.regularMaterial)
            .overlay {
                if let tint {
                    shape.fill(Color(nsColor: tint))
                }
            }
            .overlay(shape.strokeBorder(.white.opacity(0.16 * chromeOpacity)))
    }
}

extension View {
    func playerGlass(radius: CGFloat, style: PlayerGlassStyle = .overlay,
                     tint: NSColor? = nil, chromeOpacity: Double = 1, active: Bool = true) -> some View {
        modifier(PlayerGlass(radius: radius, style: style, tint: tint, chromeOpacity: chromeOpacity, active: active))
    }
}

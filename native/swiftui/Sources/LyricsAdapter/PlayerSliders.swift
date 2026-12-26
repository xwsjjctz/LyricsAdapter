// SPDX-License-Identifier: GPL-3.0-only
// Adapted from FocusModeLayout.css, focusGlass.mm and playerControlbar.mm.
import SwiftUI

/// Keep the hit target still while the track grows. GestureState also resets
/// on cancellation, e.g. when changing orientation in the middle of a drag.
struct PortraitSlider: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var volume: Double?
    let value: Double
    var continuous = false
    var preview: GestureState<Double?>?
    var span: Double = 1
    let set: (Double) -> Void

    var body: some View {
        let state = preview ?? $volume
        let active = state.wrappedValue != nil
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let amount = min(1, max(0, value))
            Capsule().fill(Color.primary.opacity(0.24))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(active ? 1 : 0.86)).frame(width: width * amount)
                }
                .frame(height: active ? 10 : 5)
                .animation(reduced ? nil : .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.16), value: active)
                .frame(width: width, height: 44).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating(state) { point, position, _ in position = fraction(point, width) * span }
                    .onChanged { point in if continuous { set(fraction(point, width)) } }
                    .onEnded { point in if !continuous { set(fraction(point, width)) } })
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
    }

    private func fraction(_ point: DragGesture.Value, _ width: CGFloat) -> Double {
        let fraction = min(1, max(0, point.location.x / width))
        return continuous ? (fraction * 100).rounded() / 100 : fraction
    }
}

/// Match the lower corners of the track to the shrinking fill, rather than
/// clamping its height to one diameter (which would overstate quiet volumes).
struct VolumeCapsule: View {
    let value: Double

    func dimensions(in size: CGSize) -> (height: CGFloat, bottomRadius: CGFloat) {
        let height = size.height * min(1, max(0, value))
        return (height, height == 0 ? size.width / 2 : min(size.width, height) / 2)
    }

    var body: some View {
        GeometryReader { proxy in
            let radius = proxy.size.width / 2
            let (height, lower) = dimensions(in: proxy.size)
            UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: lower,
                                   bottomTrailingRadius: lower, topTrailingRadius: radius, style: .circular)
                .fill(Color.primary.opacity(0.12))
                .overlay(alignment: .bottom) {
                    Capsule(style: .circular).fill(Color.primary.opacity(0.88)).frame(height: height)
                }
        }
    }
}

/// The landscape glass uses AppKit's small slider, including its native knob
/// and pressed state. Ignore incoming clock ticks until tracking has ended.
struct FocusSlider: NSViewRepresentable {
    let value: Double
    let continuous: Bool
    let label: String
    let hold: (FocusControlsIdle.Hold, Bool) -> Void
    let set: (Double) -> Void

    final class Slider: NSSlider {
        var trackingPointer = false
        var hold: ((FocusControlsIdle.Hold, Bool) -> Void)?
        var changed: ((Double) -> Void)?

        override func mouseDown(with event: NSEvent) {
            trackingPointer = true
            hold?(.drag, true)
            defer { trackingPointer = false; hold?(.drag, false) }
            super.mouseDown(with: event)
        }

        @objc func commit() { changed?(doubleValue) }
    }

    func makeNSView(context: Context) -> Slider {
        let slider = Slider()
        slider.controlSize = .small
        slider.focusRingType = .none
        slider.minValue = 0
        slider.maxValue = 1
        slider.target = slider
        slider.action = #selector(Slider.commit)
        slider.setAccessibilityLabel(label)
        return slider
    }

    func updateNSView(_ slider: Slider, context: Context) {
        slider.isContinuous = continuous
        slider.isEnabled = context.environment.isEnabled
        slider.hold = hold
        slider.changed = set
        if !slider.trackingPointer { slider.doubleValue = value }
    }
}

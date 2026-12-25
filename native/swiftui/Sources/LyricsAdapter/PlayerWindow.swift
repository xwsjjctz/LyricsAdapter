// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct PlayerWindow: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging = false
    @State private var keyboard: Any?
    @State private var controls = FocusControlsIdle()
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let portrait = size.width <= size.height
            ZStack {
                if player.preferences.lightAppearance == true {
                    Color(red: 1, green: 248/255, blue: 252/255)
                } else {
                    Color(red: 21/255, green: 18/255, blue: 29/255)
                }
                LibraryView(size: size)
                    .allowsHitTesting(!player.focus && player.panel == nil)
                    .accessibilityHidden(player.focus || player.panel != nil)
                if let track = player.current {
                    PlaybackSurface(size: size, track: track, controlsVisible: controls.visible,
                                    wake: showControls, hold: holdControls)
                        .allowsHitTesting(player.panel == nil)
                }

                if let status = player.importStatus {
                    Text(status).padding(.horizontal, 18).padding(.vertical, 10)
                        .playerGlass(radius: 18).padding(.top, 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                if let progress = player.downloadProgress {
                    HStack {
                        Text("下载中")
                        ProgressView(value: progress).frame(width: 110)
                        Button("取消") { player.cancelDownload() }
                    }
                    .padding(12).playerGlass(radius: 18).padding(.top, 36)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                if dragging {
                    RoundedRectangle(cornerRadius: 20).strokeBorder(.blue, lineWidth: 4)
                        .allowsHitTesting(false)
                    Label("松开以导入音乐", systemImage: "arrow.down.doc")
                        .padding(22).playerGlass(radius: 18).allowsHitTesting(false)
                }
                if let panel = player.panel {
                    PlayerPanel(panel: panel, size: size)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                TitleRegion().frame(maxHeight: .infinity, alignment: .top)
                if player.panel == nil && player.selecting && !player.focus {
                    SelectionBar()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 118)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                }
                if let choice = player.cycleChoice {
                    Color.black.opacity(0.28).onTapGesture { player.cycleChoice = nil }
                    ShelfSwitcher(choice: choice, size: size)
                }
            }
            .onChange(of: player.focus ? portrait : nil, initial: true) {
                controls.activate(player.focus, portrait: portrait, at: now)
            }
            .task(id: controls.deadline) {
                guard let deadline = controls.deadline else { return }
                try? await Task.sleep(for: .seconds(max(0, deadline - now)))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { controls.expire(at: now) }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: player.panel != nil)
        }
        .ignoresSafeArea()
        .modifier(RemovalPrompt())
        .sheet(item: Binding(get: { player.editing }, set: { player.editing = $0 })) { track in
            TagCopySheet(track: track)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: \.isFileURL) else { return false }
            player.add(urls)
            return true
        } isTargeted: { dragging = $0 }
        .alert("LyricsAdapter", isPresented: Binding(
            get: { player.message != nil }, set: { if !$0 { player.message = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(player.message ?? "") }
        .onChange(of: player.focus) {
            if player.focus { player.endSelection() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            player.cycleChoice = nil
        }
        .onAppear {
            keyboard = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
                handle(event) ? nil : event
            }
        }
        .onDisappear {
            if let keyboard { NSEvent.removeMonitor(keyboard) }
            keyboard = nil
        }
    }

    private func holdControls(_ reason: FocusControlsIdle.Hold, _ held: Bool) {
        controls.hold(reason, held, at: now)
    }

    private func showControls() {
        guard !controls.visible else { controls.activity(at: now); return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { controls.activity(at: now) }
    }

    /// Leave text entry, system shortcuts and the native open panel to AppKit.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if event.type == .flagsChanged {
            if let choice = player.cycleChoice, !flags.contains(.command) {
                player.cycleChoice = nil
                player.browse(choice)
            }
            return false
        }
        guard event.window?.isMainWindow == true, !(event.window is NSPanel),
              event.window?.attachedSheet == nil else { return false }
        if event.keyCode == 53 {
            if player.cycleChoice != nil { player.cycleChoice = nil }
            else if player.panel != nil { player.panel = nil }
            else if player.selecting { player.endSelection() }
            else if player.focus { player.focus = false }
            else { return false }
            return true
        }
        let cycling = flags.contains(.command) && event.keyCode == 50
        if player.panel == nil && (cycling || player.cycleChoice != nil) {
            if event.keyCode == 36, let choice = player.cycleChoice {
                player.cycleChoice = nil
                player.browse(choice)
            } else if cycling || [48, 123, 124, 125, 126].contains(event.keyCode) {
                let shelves = player.catalog.shelves
                let current = shelves.firstIndex(of: player.cycleChoice ?? player.shelf) ?? 0
                let reverse = [123, 126].contains(event.keyCode)
                    || ((cycling || event.keyCode == 48) && flags.contains(.shift))
                player.cycleChoice = shelves[(current + shelves.count + (reverse ? -1 : 1)) % shelves.count]
            }
            return true
        }
        if event.keyCode == 0 && flags.contains(.command) && player.selecting && player.panel == nil {
            player.selection = Set(player.tracks.map(\.id))
            return true
        }
        guard flags.intersection([.command, .control, .shift]).isEmpty else { return false }
        if player.panel != nil {
            if event.keyCode == 48 && (player.panel == .music || player.panel == .commands) {
                player.panel = player.panel == .music ? .commands : .music
                return true
            }
            return false
        }
        let option = event.modifierFlags.contains(.option)
        switch event.keyCode {
        case 49: if !event.isARepeat { player.toggle() }
        case 48: player.preferences.mode = player.preferences.mode.next
        case 46: player.preferences.muted.toggle()
        case 123, 124: player.seek(player.clock.time + (event.keyCode == 123 ? -1 : 1) * (option ? 30.0 : 5.0))
        case 125, 126: player.setVolume(player.preferences.volume + (event.keyCode == 125 ? -1 : 1) * (option ? 0.1 : 0.01))
        default: return false
        }
        if player.focus { showControls() }
        return true
    }
}

private struct TitleRegion: View {
    @Environment(Player.self) private var player
    @State private var hovering = false
    @State private var light = CGRect(x: 74, y: 11, width: 14, height: 14)

    var body: some View {
        WindowDragArea(light: $light)
            .frame(height: 36)
            .overlay(alignment: .topLeading) {
                Button {
                    player.panel = nil
                    player.focus.toggle()
                } label: {
                    Circle().fill(.blue.gradient)
                        .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.7))
                        .overlay {
                            if hovering {
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .heavy))
                                    .foregroundStyle(.black.opacity(0.65))
                                    .rotationEffect(.degrees(player.focus ? 180 : 0))
                            }
                        }
                        .frame(width: light.width, height: light.height)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .offset(x: light.midX - 11, y: light.midY - 11)
                .accessibilityLabel(player.focus ? "退出专注模式" : "进入专注模式")
                .onHover { hovering = $0 }
            }
    }
}

/// Align the fourth light with the real zoom button, including OS inset changes.
private struct WindowDragArea: NSViewRepresentable {
    @Binding var light: CGRect

    final class DragView: NSView {
        var aligned: ((CGRect) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarAppearsTransparent = true
            window?.titleVisibility = .hidden
            DispatchQueue.main.async { [weak self] in self?.align() }
        }

        func align() {
            guard let zoom = window?.standardWindowButton(.zoomButton),
                  let mini = window?.standardWindowButton(.miniaturizeButton) else { return }
            let a = convert(zoom.bounds, from: zoom)
            let b = convert(mini.bounds, from: mini)
            // The classic traffic lights paint a 12 pt disc in a 14×16
            // button. The current glass buttons fill a 14×14 square.
            let diameter = a.height > a.width ? a.width - 2 : a.width
            aligned?(CGRect(x: a.midX + a.midX - b.midX - diameter / 2,
                            y: bounds.height - a.midY - diameter / 2, width: diameter, height: diameter))
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.aligned = { rect in
            if rect.midX > 50 && (6...30).contains(rect.midY) && !rect.isEmpty { light = rect }
        }
        return view
    }
    func updateNSView(_ view: DragView, context: Context) {}
}

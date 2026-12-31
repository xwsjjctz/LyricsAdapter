// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Combine

private struct PlaylistRequest: Equatable {
    let shelf: Shelf
    let revision: Int
}

struct PlayerWindow: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var refreshRevision = 0
    @State private var dragging = false
    @State private var keyboard: Any?
    @State private var controls = FocusControlsIdle()
    @State private var showStartup = true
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

                if let status = player.accountImportStatus ?? player.importStatus {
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
                if showStartup {
                    StartupSplash(size: size) { showStartup = false }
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
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if let window = note.object as? NSWindow { WindowPreset.didExitFullScreen(window) }
        }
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
        .onReceive(NotificationCenter.default.publisher(for: PluginService.playlistsChanged, object: PluginService.shared)
            .receive(on: DispatchQueue.main)) { _ in refreshRevision += 1 }
        .task(id: refreshRevision) {
            #if DEBUG
            // A freshly linked development executable may need Keychain approval.
            // Restore local queues now and wait for an explicit plugin refresh.
            await player.refreshPlaylists(loadRemote: refreshRevision != 0)
            #else
            await player.refreshPlaylists()
            #endif
        }
        .task(id: PlaylistRequest(shelf: player.shelf, revision: player.playlistRevision)) {
            await player.loadPlaylistSongs()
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
            if player.cycleChoice != nil, !player.cycleModifier.isEmpty, !flags.contains(player.cycleModifier) {
                player.commitCycle()
            }
            return false
        }
        guard !showStartup, !player.recordingShortcut,
              event.window?.isMainWindow == true, !(event.window is NSPanel),
              event.window?.attachedSheet == nil else { return false }
        if event.keyCode == 53 {
            if player.cycleChoice != nil { player.cycleChoice = nil }
            else if player.panel == .managePlaylists { player.panel = .commands }
            else if player.panel != nil { player.panel = nil }
            else if player.selecting { player.endSelection() }
            else if player.focus { player.focus = false }
            else { return false }
            return true
        }
        let shortcuts = player.shortcuts
        let cycleBinding = shortcuts.binding(for: .cyclePlaylists)
        let cycling = cycleBinding.matches(event)
            || (flags.contains(.shift) && cycleBinding.matches(
                keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifiers: flags.subtracting(.shift)))
        if player.panel == nil && (cycling || player.cycleChoice != nil) {
            if cycling && event.isARepeat { return true }
            if event.keyCode == 36 && !cycling {
                player.commitCycle()
            } else if cycling || [48, 123, 124, 125, 126].contains(event.keyCode) {
                let reverse = cycling || event.keyCode == 48
                    ? flags.contains(.shift) : [123, 126].contains(event.keyCode)
                let modifier: NSEvent.ModifierFlags = flags.contains(.command) ? .command
                    : flags.contains(.control) ? .control : flags.contains(.option) ? .option : []
                player.cyclePlaylist(reverse: reverse, modifier: modifier)
            }
            return true
        }
        if event.keyCode == 0 && flags.contains(.command) && player.selecting && player.panel == nil {
            player.selection = Set(player.tracks.map(\.id))
            return true
        }
        if player.panel != nil {
            if flags.intersection([.command, .control, .option, .shift]).isEmpty,
               event.keyCode == 48 && player.panel?.isPalette == true {
                player.panel = player.panel == .music ? .commands : .music
                return true
            }
            if let action = shortcuts.action(matching: event, in: [.toggleCommandPalette, .focusSearch, .gotoSettings]) {
                return perform(action)
            }
            return false
        }
        let allowed: Set<ShortcutAction> = [
            .playPause, .skipBackward, .skipForward,
            .seekBackward5s, .seekForward5s, .seekBackward30s, .seekForward30s,
            .volumeUp, .volumeDown, .volumeUp10, .volumeDown10,
            .toggleMute, .togglePlaybackMode, .toggleFocusMode, .toggleLibraryLayout, .toggleWindowOrientation,
            .toggleCommandPalette, .focusSearch, .importMusic, .gotoSettings
        ]
        guard let action = shortcuts.action(matching: event, in: allowed) else { return false }
        if (action == .playPause || action == .toggleLibraryLayout || action == .toggleWindowOrientation) && event.isARepeat { return true }
        return perform(action)
    }

    private func perform(_ action: ShortcutAction) -> Bool {
        switch action {
        case .playPause: player.toggle()
        case .skipBackward: player.step(-1)
        case .skipForward: player.step(1)
        case .seekBackward5s: player.seek(player.clock.time - 5)
        case .seekForward5s: player.seek(player.clock.time + 5)
        case .seekBackward30s: player.seek(player.clock.time - 30)
        case .seekForward30s: player.seek(player.clock.time + 30)
        case .volumeUp: player.setVolume(player.preferences.volume + 0.01)
        case .volumeDown: player.setVolume(player.preferences.volume - 0.01)
        case .volumeUp10: player.setVolume(player.preferences.volume + 0.1)
        case .volumeDown10: player.setVolume(player.preferences.volume - 0.1)
        case .toggleMute: player.preferences.muted.toggle()
        case .togglePlaybackMode: player.preferences.mode = player.preferences.mode.next
        case .toggleFocusMode:
            guard player.current != nil else { return false }
            player.panel = nil
            player.focus.toggle()
        case .toggleLibraryLayout:
            player.toggleLibraryLayout()
        case .toggleWindowOrientation:
            WindowPreset.apply()
        case .toggleCommandPalette:
            player.panel = player.panel?.isPalette == true ? nil : .music
        case .focusSearch:
            player.panel = .music
        case .importMusic:
            player.chooseFiles()
        case .gotoSettings:
            player.panel = player.panel == .settings ? nil : .settings
        case .cyclePlaylists:
            return false
        }
        if player.focus && action.scope == .player { showControls() }
        return true
    }
}

private struct TitleRegion: View {
    @Environment(Player.self) private var player
    @Environment(\.appearsActive) private var active
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false
    @FocusState private var focused: Bool
    @State private var light = CGRect.zero

    var body: some View {
        WindowDragArea(light: $light)
            .frame(height: 36)
            .overlay(alignment: .topLeading) {
                if !light.isEmpty {
                    Button {
                        player.panel = nil
                        player.focus.toggle()
                    } label: {
                        FocusLight(active: active, dark: player.focus || colorScheme == .dark)
                            .frame(width: light.width, height: light.height)
                            .overlay {
                                Image(systemName: "chevron.down")
                                    .resizable().fontWeight(.semibold)
                                    .frame(width: 5.65, height: 3.275)
                                    .frame(width: 12, height: 12)
                                    .foregroundStyle(Color(red: 0, green: 32/255, blue: 96/255).opacity(0.75))
                                    .rotationEffect(.degrees(player.focus ? 0 : 180))
                                    .animation(reduced ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.25),
                                               value: player.focus)
                                    .opacity((hovering || focused) && active ? 1 : 0)
                                    .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovering || focused)
                            }
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focused($focused).focusEffectDisabled()
                    .disabled(player.current == nil)
                    .accessibilityLabel(player.focus ? "退出专注模式" : "进入专注模式")
                    .onHover { hovering = $0 }
                    .onDisappear { hovering = false }
                    .offset(x: light.midX - 11, y: light.midY - 11)
                }
            }
    }
}

/// Matches macOS 27 traffic lights: translucent fill plus polar top/bottom
/// specular arcs that fade to zero along the left and right sides.
private struct FocusLight: View {
    let active: Bool
    let dark: Bool

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let disc = Path(ellipseIn: bounds)
            let blue = Color(red: 59/255, green: 130/255, blue: 246/255)
            context.clip(to: disc)
            guard #available(macOS 27, *) else {
                let inactive = dark ? Color.white.opacity(0.15) : Color.black.opacity(0.12)
                context.fill(Path(bounds), with: .color(active ? blue : inactive))
                return
            }
            let end = CGPoint(x: 0, y: size.height)
            let gradient: Gradient
            let rim: Color
            if active {
                gradient = Gradient(stops: [
                    .init(color: Color(red: 93/255, green: 152/255, blue: 248/255), location: 0),
                    .init(color: blue, location: 0.32),
                    .init(color: blue, location: 0.48),
                    .init(color: Color(red: 90/255, green: 149/255, blue: 246/255), location: 0.64),
                    .init(color: Color(red: 98/255, green: 153/255, blue: 245/255), location: 1)
                ])
                rim = Color(red: 196/255, green: 222/255, blue: 1)
            } else if dark {
                gradient = Gradient(stops: [
                    .init(color: .white.opacity(0.182), location: 0.30),
                    .init(color: .white.opacity(0.140), location: 0.72)
                ])
                rim = Color(red: 186/255, green: 184/255, blue: 184/255)
            } else {
                gradient = Gradient(stops: [
                    .init(color: .black.opacity(0.125), location: 0.30),
                    .init(color: .black.opacity(0.100), location: 0.72)
                ])
                rim = .white
            }
            context.fill(Path(bounds), with: .linearGradient(gradient, startPoint: .zero, endPoint: end))

            // Two inset strokes shaded with a polar vertical gradient reproduce
            // the native 2px top/bottom highlight falloff without brightening
            // the left or right sides.
            let innerRim = Gradient(stops: [
                .init(color: rim.opacity(0.43), location: 0.00),
                .init(color: rim.opacity(0.20), location: 0.07),
                .init(color: rim.opacity(0.07), location: 0.15),
                .init(color: rim.opacity(0.00), location: 0.25),
                .init(color: rim.opacity(0.00), location: 0.75),
                .init(color: rim.opacity(0.06), location: 0.85),
                .init(color: rim.opacity(0.18), location: 0.93),
                .init(color: rim.opacity(0.39), location: 1.00)
            ])
            let outerRim = Gradient(stops: [
                .init(color: rim.opacity(0.90), location: 0.00),
                .init(color: rim.opacity(0.44), location: 0.07),
                .init(color: rim.opacity(0.16), location: 0.15),
                .init(color: rim.opacity(0.05), location: 0.26),
                .init(color: rim.opacity(0.00), location: 0.36),
                .init(color: rim.opacity(0.00), location: 0.64),
                .init(color: rim.opacity(0.04), location: 0.74),
                .init(color: rim.opacity(0.13), location: 0.85),
                .init(color: rim.opacity(0.39), location: 0.93),
                .init(color: rim.opacity(0.84), location: 1.00)
            ])
            context.stroke(Path(ellipseIn: bounds.insetBy(dx: 0.5, dy: 0.5)),
                           with: .linearGradient(innerRim, startPoint: .zero, endPoint: end), lineWidth: 1.0)
            context.stroke(Path(ellipseIn: bounds.insetBy(dx: 0.25, dy: 0.25)),
                           with: .linearGradient(outerRim, startPoint: .zero, endPoint: end), lineWidth: 0.5)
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
            let center = NotificationCenter.default
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                         NSWindow.didChangeScreenNotification] {
                center.removeObserver(self, name: name, object: nil)
                if let window {
                    center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: window)
                }
            }
            if window != nil { scheduleAlignment() }
        }

        @objc private func refresh(_ notification: Notification) { scheduleAlignment() }

        private func scheduleAlignment() {
            DispatchQueue.main.async { [weak self] in self?.align() }
        }

        func align() {
            guard let window else { return }
            guard !window.styleMask.contains(.fullScreen),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let mini = window.standardWindowButton(.miniaturizeButton) else {
                aligned?(.zero)
                return
            }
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
            if rect.isEmpty || (rect.midX > 50 && (6...30).contains(rect.midY)) { light = rect }
        }
        return view
    }
    func updateNSView(_ view: DragView, context: Context) {}
}

/// Mirrors Electron's startup splash (`startup.css` + `startupScreen.ts`):
/// soft gradient illustration + rounded app icon held briefly, then the icon
/// scales to 1.85× while fading out ahead of the backdrop.
private struct StartupSplash: View {
    let size: CGSize
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealBackdrop = false
    @State private var revealIcon = false
    @State private var backgroundImage: NSImage? = Artwork.bundled("wall-background", ext: "jpg")
        .flatMap(NSImage.init(contentsOf:))
    @State private var iconImage: NSImage? = Artwork.bundled("default")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        let iconSize = min(112, max(88, min(size.width, size.height) * 0.12))
        let iconShape = RoundedRectangle.artworkIcon(edge: iconSize)
        ZStack {
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 1, green: 197/255, blue: 209/255), location: 0),
                        .init(color: Color(red: 209/255, green: 166/255, blue: 243/255), location: 0.55),
                        .init(color: Color(red: 124/255, green: 198/255, blue: 252/255), location: 1)
                    ],
                    startPoint: UnitPoint(x: 0.21, y: 0),
                    endPoint: UnitPoint(x: 0.79, y: 1)
                )
                if let backgroundImage {
                    Image(nsImage: backgroundImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
            }
            .opacity(revealBackdrop ? 0 : 1)

            Group {
                if let iconImage {
                    Image(nsImage: iconImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color(red: 209/255, green: 166/255, blue: 243/255)
                }
            }
            .frame(width: iconSize, height: iconSize)
            .clipShape(iconShape)
            .shadow(color: Color(red: 94/255, green: 62/255, blue: 145/255).opacity(0.20), radius: 24, x: 0, y: 18)
            .shadow(color: Color(red: 94/255, green: 62/255, blue: 145/255).opacity(0.08), radius: 3, x: 0, y: 2)
            .scaleEffect(revealIcon && !reduceMotion ? 1.85 : 1)
            .opacity(revealIcon ? 0 : 1)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(!revealIcon)
        .accessibilityLabel("LyricsAdapter")
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                onFinish()
                return
            }
            withAnimation(.timingCurve(0.2, 0.7, 0.3, 1, duration: 0.56)) {
                revealIcon = true
            }
            withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.493).delay(0.067)) {
                revealBackdrop = true
            }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            onFinish()
        }
    }
}

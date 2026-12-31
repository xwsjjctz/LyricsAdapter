// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct PlayerPanel: View {
    @Environment(Player.self) private var player
    let panel: Panel
    let size: CGSize

    var body: some View {
        let maxHeight = min(560, size.height * 0.72)
        let palette = panel.isPalette
        ZStack(alignment: .top) {
            Color.black.opacity(palette ? 0.18 : 0.24).onTapGesture { player.panel = nil }
            Group {
                switch panel {
                case .settings: PlayerSettings(width: min(640, size.width - 32))
                case .online: OnlineSearchPanel()
                case .music, .commands, .managePlaylists:
                    CommandPaletteView(mode: panel, maxHeight: maxHeight,
                                       shortcutLabel: { player.shortcuts.display(forActionID: $0) })
                case .credits: CreditsView()
                }
            }
            .scrollIndicators(.never)
            .frame(width: min(640, size.width - 32), height: palette ? nil : maxHeight)
            .playerGlass(radius: 22, style: .panel)
            .padding(.top, floor(size.height * 0.14))
        }
    }
}

struct SettingsCard<Rows: View>: View {
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: rows()) { items in
                ForEach(items) { item in
                    if item.id != items.first?.id {
                        Color.primary.opacity(0.08).frame(height: 1).padding(.leading, 12)
                    }
                    item.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                }
            }
        }
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 12))
    }
}

private struct PlayerSettings: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduced
    let width: CGFloat
    @State private var section = SettingsSection.general
    @State private var locked = false
    @State private var scrolled = false
    @State private var position = ScrollPosition(edge: .top)
    @State private var headings = [SettingsSection: CGFloat]()
    @State private var cloudSettings = CloudSettingsState()

    private func tr(_ key: String) -> String { L10n.string(key, language: player.language) }

    var body: some View {
        VStack(spacing: 0) {
            SettingsHeader(width: width, selected: section, unsaved: cloudSettings.hasDraft,
                           language: player.language, select: select) {
                player.panel = nil
            }
            // Recreate just the header when icon/font breakpoints or language change.
            // AppKit otherwise measures the previous intrinsic widths on this pass.
            .id("\(width < 560)-\(width < 440)-\(player.language.rawValue)")
            .frame(width: width, height: 50)
            .overlay(alignment: .bottom) { if scrolled { Divider() } }
            // Keep all sections mounted: navigation must not discard a draft or
            // cancel a running connection, plugin installation or update check.
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    group(.general) {
                        SettingsCard {
                            HStack(spacing: 12) {
                                Text(tr("settings.language"))
                                Spacer()
                                Picker(tr("settings.language"),
                                       selection: Binding(get: { player.language }, set: { player.language = $0 })) {
                                    ForEach(AppLanguage.allCases) { option in
                                        Text(option.displayName(for: player.language)).tag(option)
                                    }
                                }
                                .labelsHidden().pickerStyle(.menu).fixedSize()
                            }
                            Button { player.panel = .credits } label: {
                                HStack {
                                    Text(tr("settings.about"))
                                    Spacer()
                                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                                    Text("LyricsAdapter v\(version ?? "0.7.4")").foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        AppUpdaterSettingsSection(language: player.language)
                    }
                    group(.plugins) {
                        OnlineQualityPicker()
                        PluginSettingsView(language: player.language)
                    }
                    group(.cloud) {
                        CloudSettingsView(state: cloudSettings, language: player.language,
                                          onConnectCloud: player.connectCloud)
                    }
                    group(.experimental) { focusSettings }
                    group(.shortcuts) {
                        ShortcutSettingsView(
                            preferences: Binding(get: { player.shortcuts }, set: { player.shortcuts = $0 }),
                            wide: width >= 520,
                            language: player.language,
                            onRecordingChanged: { player.recordingShortcut = $0 }
                        )
                    }
                }
                .font(.system(size: 13)).toggleStyle(.switch)
                .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 22)
                .coordinateSpace(name: "settingsContent")
            }
            .onDisappear { player.recordingShortcut = false }
            .scrollPosition($position)
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating { locked = false }
            }
            .onScrollGeometryChange(for: CGPoint.self) { geometry in
                CGPoint(x: geometry.contentOffset.y, y: geometry.contentSize.height - geometry.visibleRect.maxY)
            } action: { _, metrics in
                scrolled = metrics.x >= 1
                if !locked || position.isPositionedByUser {
                    locked = false
                    section = SettingsSection.visible(at: metrics.x, bottom: metrics.y, headings: headings)
                }
            }
        }
    }

    private func group(_ id: SettingsSection, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(id.title(for: player.language)).font(.system(size: 13, weight: .bold)).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("settingsContent")).minY }) { top in
            headings[id] = top
            if locked && section == id { position.scrollTo(y: max(0, top - 12)) }
        }
    }

    private func select(_ id: SettingsSection) {
        section = id
        locked = true
        withAnimation(reduced ? nil : .easeInOut(duration: 0.25)) {
            position.scrollTo(y: max(0, (headings[id] ?? 0) - 12))
        }
    }

    private var focusSettings: some View {
        @Bindable var player = player
        return VStack(alignment: .leading, spacing: 10) {
            Text(tr("settings.focusMode")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            SettingsCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tr("settings.focusMode.glassExpansion"))
                        Text(tr("settings.focusMode.glassExpansionDesc"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Toggle(tr("settings.focusMode.glassExpansion"), isOn: Binding(
                        get: { player.preferences.glassExpansion ?? true },
                        set: { player.preferences.glassExpansion = $0 }
                    )).labelsHidden().controlSize(.small)
                }
                HStack {
                    Text(tr("settings.focusMode.flowingBackdrop"))
                    Spacer()
                    Toggle(tr("settings.focusMode.flowingBackdrop"), isOn: Binding(
                        get: { player.preferences.flowingBackdrop ?? true },
                        set: { player.preferences.flowingBackdrop = $0 }
                    )).labelsHidden().controlSize(.small)
                }
                slider(tr("settings.focusMode.backdropOpacity"), Binding(
                    get: { player.preferences.backdropOpacity ?? 1 },
                    set: { player.preferences.backdropOpacity = $0 }
                ), 0...1, opacity: true)
                if player.preferences.flowingBackdrop == false {
                    slider(tr("settings.focusMode.backdropBlur"), $player.preferences.blur, 40...80)
                }
                slider(tr("settings.focusMode.lyricSize"), $player.preferences.lyricSize, Preferences.lyricSizeRange)
                slider(tr("settings.focusMode.lineGap"), $player.preferences.lineGap, 12...48)
            }
        }
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        opacity: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(label).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Slider(value: Binding(get: { value.wrappedValue }, set: { next in
                value.wrappedValue = opacity ? (next * 100).rounded() / 100 : next.rounded()
            }), in: range).labelsHidden().tint(Color.accentColor)
                .frame(width: 132).accessibilityLabel(label)
            Text(opacity ? String(format: "%.2f", value.wrappedValue) : "\(Int(value.wrappedValue))px")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }
}

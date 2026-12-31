> 历史资料 · Electron 客户端。保留当时的行为、路径与设想，当前开发请查阅[原生双端文档](../../../README.md)。

# macOS Native Liquid Glass Surfaces

The main player and FocusMode use region-scoped native playback bars when running on
macOS 26+ with a bridge built against the macOS 26 SDK. Windows, Linux, older macOS
and missing/outdated native bridges retain the existing web controls.

## Ownership

- `useFocusGlassControls.ts` synchronizes presentation state at four playback clock updates per second, sampling the DOM rectangle and
  effective opacity at display frequency only during transitions/resizing and routes native actions through the existing player callbacks.
  Changing the surface does not create an audio player or alter library state.
- `focusGlassHandlers.ts` validates payloads and binds a surface to its owning main
  frame. Reloading or destroying that frame releases native views and callbacks.
- `native/macos-statusbar-native/src/focusGlass.mm` implements an independent
  AppKit surface within the existing macOS Node-API package. It adds
  `NSGlassEffectView` siblings above Chromium's content, placing buttons, sliders
  and labels in the glass's supported `contentView` slot. No private APIs, second
  renderer, screenshot-based backgrounds or playback timers are used.
- `usePlayerControlbar.ts` replaces the main bar with one geometry anchor after
  native startup. `playerControlbarHandlers.ts` validates its state and resolves
  cover artwork separately, so the frequent playback clock payload stays small.
- `native/macos-statusbar-native/src/playerControlbar.mm` owns the main bar's
  `NSGlassEffectView`, artwork, labels, SF Symbol buttons and a native seek slider.
  Hovering the volume button reveals a vertical volume capsule 8 pt above
  the bar, centred on the speaker;
  native actions remain intents handled by the existing React player controller.
- The view is centered relative to the native content bounds, follows window
  resizing and scales with FocusMode. Its transparent host passes hits outside
  the controls through to Chromium. Playback position is committed on slider
  release; incoming position updates do not overwrite a slider during a drag.
- Native geometry/opacity follows the actual DOM transition, including entry,
  exit, auto-hide and reversals. There is no independent native fade. The compact
  350 × 96 pt bar contains seek, playback mode, transport, mute and volume slider;
  volume does not open a second surface. Theme-transition overrides preserve
  Tailwind’s separate `translate` animation; Reduced Motion disables the page and
  controls transitions together. AppKit adapts glass to contrast and
  transparency preferences, with an opaque backing for Reduce Transparency.
- Menu-bar lyrics reuse their visible-rect tracking area and reconcile hover with
  the current pointer position after playback updates. Spurious tracking exits
  cannot replace controls with lyrics while the pointer remains inside.

## Settings sheet

On macOS 26+ (Darwin 25+) settings open as an AppKit sheet inside the player window,
on the same Regular `NSGlassEffectView`, 22 pt radius and frame as the native Cmd+K
palette (640 pt wide, 14% from the top, at most 560 pt or 72% tall). Windows, Linux,
older macOS, `LYRICS_ADAPTER_DISABLE_NATIVE_GLASS=1` and native start/update failures
keep the web `SettingsView`.

- `src/components/settings/native/NativeSettings.tsx` reuses the web sheet's hooks
  (`useGeneralSettings`, `useMusicPluginManager`, `useShortcutEditor`, …), so values,
  drafts and saving stay in React. `nativeSettingsModel.ts` turns them into a
  snapshot of sections, blocks, rows and controls; `NativePluginCard.tsx` reports each
  plugin card's rows. The page keeps only the dimming backdrop.
- `electron/ipc/nativeSettingsHandlers.ts` validates every snapshot (size limits,
  `https:` links, PNG data images) and binds the sheet to one main frame.
  `native/macos-statusbar-native/src/nativeSettings.mm` renders it and returns
  intents only (button, switch, popup, slider, field, shortcut recording, dialog,
  close, visible section) on `native-settings-action`. Keys outside text fields and
  Cmd chords that no menu item takes are forwarded to the player's shortcuts.
- The header follows macOS 26 sheets: a circular glass close button on the leading
  side and a system `NSSegmentedControl` (one segment per section, so selection gets
  the Liquid Glass lens) centred on the sheet. A sheet under 520 pt drops the segment
  symbols; an unsaved section's segment carries a template dot. The header divider
  only appears once the list scrolls beneath it.
- Closing hides the sheet and keeps its views; a reload or a destroyed window removes
  them. About four seconds after startup `NativeSettingsPrewarm` builds the hidden
  sheet once (a few MB in the main process, no second renderer), so opening settings
  is a snapshot update of about 10 ms.


## Color decisions

FocusMode uses Clear glass with a faint neutral tint. The main bar and its
volume capsule use Regular glass tinted black or white at 30%. The palette and
settings use Regular glass at 36% black or 42% white. The playlist switcher
uses Clear glass at 30% over a 6 px blur confined to the panel. The two bars
have a directional rim; their labels use semantic colours and the active
playback mode uses the system accent.

The main playback bar is a single native `NSGlassEffectView` on macOS 26+.
Its `contentView` contains the cover/focus button, synchronized title and
artist marquees, transport and mode buttons, time labels, seek slider and
volume button. The 720 × 72 pt DOM anchor controls placement and transition
geometry; the web control tree is not left underneath the refractive material.
Artwork is fetched and resized in the main process only when its URL changes.
Reduced transparency receives an opaque semantic backing from AppKit.

The library scrolls behind the macOS floating bar. A shared 102 px bottom inset
(panel height + bottom gap + clearance) is included in real/virtual list padding,
scroll bounds, automatic location and floating list actions. This lets the last
row scroll fully above the panel and remain selectable. Album/artist categories
also reserve this clearance. Browse/metadata content keeps a bottom safe area.

The main native bar follows resize/layout transitions and hides as one unit when its
anchor is occluded by web overlays. Settings/theme panels explicitly suspend it;
FocusMode moves it with the existing page transition. Reload/unmount disposes the
native host. A bounded animation sampler handles geometry changes; ordinary playback
updates do not start a permanent animation loop.

The public glass API exposes style, tint and corner radius, not a Dock preset or
arbitrary blur radius. The already-blurred FocusMode backdrop also supplies less
detail to refract than windows/desktop content beneath the Dock. The current
FocusMode surface uses the original standard system material.

References: [Apple Color guidance](https://developer.apple.com/design/human-interface-guidelines/color),
[Materials](https://developer.apple.com/design/human-interface-guidelines/materials),
[NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview).

## Windows visual counterpart

Windows keeps its Fluent layout, Material icons, lyrics and playback controls.
Only the backing uses the live Chromium backdrop. The Regular bars, palette,
settings and playlist switcher use a refractive edge; the lyrics bar retains
its original Clear profile. There is no native overlay or screen capture.

`scripts/generateGlassLens.cpp` produces `assets/glass-lens.png` offline
(see its header for the MSVC commands). Each tile stores inward displacement
in red/green and rim opacity in blue. `src/components/ui/LiquidGlass.tsx`
stretches the straight edges and caches one encoded map per surface. Normal
builds use the checked-in PNG; no new native runtime is required. Compare the
Windows screenshots in `test-results/electron/` after running
`npm run test:e2e:run -- electron.windows-glass.spec.ts`.

## Verification

```bash
npm run native:rebuild:macos-statusbar
npm run check
npm run test:e2e:run -- electron.focus-glass.spec.ts electron.focus-memory.spec.ts electron.settings-glass.spec.ts
```

The native E2E requires macOS 26 and the native build's Electron headers. It compiles
an AppKit test probe into a temporary directory, activates real controls and checks
playback, seeking, inline volume, animation alignment, resizing, visibility and teardown.
It also checks the main `NSGlassEffectView`, artwork/title state, every playback
intent, web-overlay occlusion and coexistence with FocusMode.
An isolated AppKit window also checks 100 menu-bar playback/layout/exit cycles
with the pointer held inside, then verifies a genuine exit with isolated user data.
The probe is never shipped. `FOCUS_GLASS_SCREENSHOTS=1` additionally captures only
the test window with `screencapture` (requires existing screen recording access).
Playwright's renderer screenshots alone cannot include AppKit overlays.

`LYRICS_ADAPTER_DISABLE_NATIVE_GLASS=1` explicitly exercises the web fallback;
the general smoke and lyric-animation tests use this while the dedicated native
spec covers the new surface. Windows rendering and pre-macOS-26 execution still
need their respective platform checks; no OS accessibility preferences are changed
by the tests.

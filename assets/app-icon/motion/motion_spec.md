# LyricsAdapter App Icon — Motion Specification

## 1. Source & Geometry Audit

- **Raster reference**: [assets/app-icon/icon.png](../icon.png) (`1024×1024`, RGBA)
- **Existing vector base**: [assets/app-icon/icon.svg](../icon.svg) (`1024×1024`, clean semantic Bézier & gradient reconstruction)
- **Motion-ready vector**: [assets/app-icon/motion/logo.svg](logo.svg)
  - Preserves exact paths, gradients, bevels, and shadows of `icon.svg`.
  - Adds split-fill draw-on masks (`#mask-ribbon-body` with `#front-mask-clip` / `#curl-mask-clip`, and `#mask-ribbon-tail`) using `pathLength="1"` and `stroke-linecap="butt"` + `stroke-dasharray: 1 1` so there are zero start-frame cap dots, zero cross-seam bleeds, and zero handoff stalls.
  - Dynamically masks `#music-shadow` inside `filter="url(#ribbon-shadow)"` so the soft tinted drop shadow grows organically with the unfurling ribbon.
  - Static pixel comparison vs `assets/app-icon/icon.svg` at `1024×1024`: `maxChDiff = 2 / 255`, `0` pixels exceeding `±2` (pure 8-bit mask compositing rounding).

### Semantic Part Inventory

| Part ID | Role | Motion Role |
|---|---|---|
| `#background` | Aurora pink–violet–blue squircle tile | Act I gentle rise & scale settle |
| `#tile-rim-glow` | Soft specular inner bevel rim | Secondary rim-light bloom |
| `#music-ribbon` | Curled 3D white silk musical note (`L` + eighth note) | Act II airborne silk glide + settle |
| `#mask-spine-front` | Front diagonal stem + bottom bowl spine (`744.1px`) | Split-fill draw segment 1 (`230ms → 549ms`) |
| `#mask-spine-curl` | Inner bowl curl spine (`257.4px`, `14px` fold overlap) | Split-fill draw segment 2 (`544ms → 670ms`) |
| `#mask-spine-tail` | Right silk tail spine (`194.9px`, after `72px` behind-stem transit) | Split-fill draw segment 3 (`725ms → 1170ms`) |
| `#ribbon-tail-motion` / `#tail-shadow-motion` | Tail & synchronized tail shadow | Airy silk follow-through flutter |
| `#ribbon-glint` | Pearlescent leading sheen (`opacity="0"` at rest) | Bridges behind-stem transit cleanly |
| `#lyric-top`, `#lyric-middle`, `#lyric-bottom` | Three left piano keys / lyric bars | Act III slow, dreamy staggered fade-in |

---

## 2. Brand Personality & Parameter Derivation

- **Personality words**: **Fluid, Luminous, Lyrical** (灵动、温润、富有韵律)
- **Axes**: Medium-Low Energy × Warm Approachable–Premium Tone (macOS craft music player)
- **Usage context**: Splash / Showcase Reveal (`1700ms` unified clock, Golden Ratio `~20% : 50% : 30%`)
- **Exaggeration & overshoot bounds**: Subtle (`≤ 1.2%` tile overshoot, `0%` rigid squash on main reveal; squash reserved for tactile `Press` atomic study).

### Design Tokens (literal `cubic-bezier(...)` written in every `@keyframes`)

- `--p2m-duration`: `1700ms`
- `--p2m-ease-stage`: `cubic-bezier(0.16, 1, 0.3, 1)`
- `--p2m-ease-ribbon-master`: `cubic-bezier(0.32, 0.0, 0.14, 1.0)`
  - Exact de Casteljau segment 1 (`#mask-spine-front`): `cubic-bezier(0.5302, 0.0000, 0.5945, 0.5333)`
  - Exact de Casteljau segment 2 (`#mask-spine-curl`): `cubic-bezier(0.2634, 0.3555, 0.5844, 0.6993)`
  - Exact de Casteljau segment 3 (`#mask-spine-tail`): `cubic-bezier(0.2304, 0.6002, 0.5469, 1.0000)`
- `--p2m-ease-keys` (motion): `cubic-bezier(0.22, 1, 0.36, 1)`
- Key fade opacity: `cubic-bezier(0.4, 0, 0.2, 1)` (gentle symmetric S-curve for slow, lyrical fade-in)
- `--p2m-ease-settle`: `cubic-bezier(0.37, 0, 0.2, 1)`

---

## 3. Choreography Timeline (`1700ms`)

| Phase | Window | Elements | Action & Principles |
|---|---|---|---|
| **Act I — Staging & Anticipation** | `0ms – 442ms` (`0% – 26%`) | `#background`, `#tile-rim-glow` | Squircle tile rises gently (`+16px → -2px → 0`, `scale 0.90 → 1.012 → 1`) while rim light blooms (**Staging**, **Anticipation**, **Slow In/Out**). |
| **Act II — Silk Ribbon Unfurl** | `230ms – 1292ms` (`13.5% – 76%`) | `#music-ribbon`, `#mask-spine-front/curl/tail`, `#ribbon-tail-motion`, `#ribbon-glint` | One continuous silk ribbon sweeps from top-right down the stem, curls up-over the note head, passes behind the stem (`670ms → 725ms`, bridged by subtle pearlescent glint), and unfurls out the right tail with airy flutter (**Arcs**, **Solid Drawing**, **Follow Through**, **Secondary Action**). |
| **Act III — Piano Keys Slow Fade-In** | `920ms – 1660ms` (`54.1% – 97.6%`) | `#lyric-top`, `#lyric-middle`, `#lyric-bottom` | Top → middle → bottom bars fade in slowly (`480ms` S-curve opacity + `440ms` gentle `-12px → 0` slide) staggered by `130ms` (**Overlapping Action**, **Timing**, **Appeal**). |
| **Final Hold** | `1660ms – 1700ms` (`97.6% – 100%`) | All elements | Exact identity resting state (**Final Frame Contract**). |

---

## 4. Atomic Motion Studies & Controls (`logo_motion.html`)

- **Atomic studies** (all derived from `logo.svg`): `Hover` (lift & gentle tilt), `Pulse` (calm 3.2s breathing loop), `Arc` (elastic spring swing), `Press` (volume-preserving squash & stretch).
- **Controls**: Replay button (plus click icon), Slow motion toggle (`0.25x`), Dark/Light stage toggle, live Speed slider (`0.25x – 2.50x`).
- **Accessibility & QA hooks**: `prefers-reduced-motion: reduce`, `?t=<ms>`, `?static=1`, `?theme=dark`, `?bg=<color>`, `window.__p2mReady`.

---

## 5. Verification Summary

- **Easing probe (Chromium)**: Confirmed non-linear de Casteljau progression on all three ribbon spines and S-curve opacity on `#lyric-top` (`t=1120ms: 0.646` vs linear `0.350`).
- **Ink-delta continuity sweep**: Smooth continuous pixel flow across the front→curl fold (`510–610ms`: `2132–3366 px/10ms`, zero stall+pop) and behind-stem→tail transition (`660–790ms`, smoothly bridged by shimmer & glide).
- **Same-pipeline Final Frame Contract (`?static=1` vs `?t=1700`)**: `diffPx = 0`, `maxCh = 0` (**EXACT 0 DIFF**).

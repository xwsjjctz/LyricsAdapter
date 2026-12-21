import { useLayoutEffect, useRef, type RefObject } from 'react';

export const FOCUS_EXPANSION_MS = 450;
const timing = { id: 'focus-expansion', duration: FOCUS_EXPANSION_MS, fill: 'both' } as const;
// Give the glass a head start so portrait artwork doesn't fly over bare library text.
const movement = { ...timing, easing: 'cubic-bezier(.55, 0, .36, 1)' };

function fade(element: Element, start: number, end: number) {
  return element.animate([
    { opacity: 0 }, { opacity: 0, offset: start }, { opacity: 1, offset: end }, { opacity: 1 },
  ], timing);
}

function readLabel(line: Element) {
  // Measure the viewport, never the moving (and sometimes duplicated) marquee.
  const rect = (line.querySelector('.overflow-marquee') ?? line).getBoundingClientRect();
  return { rect, fontSize: parseFloat(getComputedStyle(line).fontSize) };
}

function readControlbar(bar: HTMLElement) {
  if (bar.hasAttribute('data-native-controlbar')) {
    // AppKit uses a bottom-left origin. Mirror -[LAPlayerControlbarHost layout]
    // in playerControlbar.mm, including its half-point vertical alignment.
    const rect = bar.getBoundingClientRect();
    const center = rect.bottom - Math.floor(rect.height / 2) - .5;
    // Compact: 70pt leading inset, 10pt gap, 106pt transport, 14pt trailing inset.
    const width = bar.dataset['controlbarLayout'] === 'compact' ? Math.max(0, rect.width - 70 - 10 - 106 - 14) : 116;
    return {
      cover: new DOMRect(rect.left + 14, center - 22, 44, 44), radius: 12,
      title: { rect: new DOMRect(rect.left + 72, center - 21, Math.max(0, width - 4), 18), fontSize: 12.5 },
      artist: { rect: new DOMRect(rect.left + 72, center + 1, Math.max(0, width - 4), 16), fontSize: 10.5 },
    };
  }
  const cover = bar.querySelector<HTMLElement>('.player-track-cover');
  const text = bar.querySelector<HTMLElement>('.player-track-text');
  const title = text?.querySelector('.player-track-title');
  const artist = text?.querySelector('.player-track-artist');
  if (!cover || !text || !title || !artist) return;
  return {
    cover: cover.getBoundingClientRect(), radius: parseFloat(getComputedStyle(cover).borderTopLeftRadius) || 0,
    title: readLabel(title), artist: readLabel(artist),
  };
}

// Keep the final typesetting throughout. Anchor each line to its first visible
// glyph, not the left edge of its centred, full-width block.
function labelFrames(line: Element, source: ReturnType<typeof readLabel>, cover: DOMRect, drop: number) {
  const rect = line.getBoundingClientRect();
  const style = getComputedStyle(line);
  const scale = source.fontSize / parseFloat(style.fontSize);
  const lineHeight = parseFloat(style.lineHeight) || rect.height;
  const range = document.createRange();
  range.selectNodeContents(line);
  const first = range.getClientRects()[0];
  const indent = Math.max(0, (first?.left ?? rect.left) - rect.left);
  const dx = source.rect.left - rect.left - indent * scale;
  const dy = source.rect.top - rect.top + (source.rect.height - lineHeight * scale) / 2;
  const wrapped = rect.height > lineHeight + 1;
  const overflow = first && first.width * scale > source.rect.width
    ? Math.max(0, rect.width - indent - source.rect.width / scale) : 0;

  // First follow the right edge of the growing cover, then curve underneath
  // it. Both lines take the same vertical detour, so their spacing interpolates
  // from the bar to the final layout. Portrait needs only a straight path.
  const turn = drop ? cover.right - rect.left - indent : 0;
  const frames: Keyframe[] = Array.from({ length: 11 }, (_, index) => {
    const p = index / 10;
    const remaining = 1 - p;
    const x = dx * remaining + turn * 1.5 * p * remaining ** 2;
    const y = dy * remaining + drop * (remaining - remaining ** 5);
    const zoom = scale * remaining + p;
    return { transformOrigin: 'top left', transform: `translate(${x}px, ${y}px) scale(${zoom})` };
  });

  // Only long labels need a feathered reveal. Keep it local to the text,
  // not the whole artwork column, and finish before the flight settles.
  const reveal: Keyframe[] = [];
  if (wrapped || overflow > 0) {
    const maskImage = wrapped
      ? 'linear-gradient(black 50%, transparent 60%)'
      : 'linear-gradient(to right, black 50%, transparent 54%)';
    const maskSize = wrapped ? '100% 200%' : '200% 100%';
    const maskPosition = wrapped ? '0 65%' : `-${overflow}px 0`;
    reveal.push(
      { maskImage, maskSize, maskPosition },
      { maskImage, maskSize, maskPosition: '0 0', offset: .72 },
      { maskImage, maskSize, maskPosition: '0 0' },
    );
  }
  return { frames, reveal };
}

// Budget the actual growing rectangle in device pixels. The long and short
// edges expand together: added area at t is linear*t + quadratic*t².
function glassReach(panel: DOMRect, viewport: DOMRect, dpr: number) {
  const dw = Math.max(0, viewport.width - panel.width);
  const dh = Math.max(0, viewport.height - panel.height);
  const linear = panel.width * dh + panel.height * dw;
  const budget = 480_000 / (dpr * dpr);
  return Math.min(.4, 2 * budget / (linear + Math.sqrt(linear ** 2 + 4 * dw * dh * budget)));
}

function clipFrame(rect: DOMRect, bounds: DOMRect, radius: number, offset: number, easing = 'linear') {
  const inset = [rect.top - bounds.top, bounds.right - rect.right, bounds.bottom - rect.bottom, rect.left - bounds.left];
  return { offset, easing, clipPath: `inset(${inset.join('px ')}px round ${radius}px)` };
}

function revealBackdrop(glass: HTMLElement, backdrop: HTMLElement, panel: DOMRect, viewport: DOMRect, radius: number) {
  const dpr = Math.max(1, window.devicePixelRatio);
  const reach = glassReach(panel, viewport, dpr);
  const towards = (from: number, to: number) => from + (to - from) * reach;
  const limit = new DOMRect(
    towards(panel.x, viewport.x), towards(panel.y, viewport.y),
    towards(panel.width, viewport.width), towards(panel.height, viewport.height),
  );
  Object.assign(glass.style, {
    left: `${limit.left}px`, top: `${limit.top}px`, width: `${limit.width}px`, height: `${limit.height}px`,
    borderRadius: `${radius}px`,
  });

  // Animate the small surface with a transform rather than a second changing
  // clip. Its edges track the album aperture until the album covers it.
  const start = `translate(${panel.x - limit.x}px, ${panel.y - limit.y}px) scale(${panel.width / limit.width}, ${panel.height / limit.height})`;
  // A short aperture must not hold the artwork back on high-DPI screens.
  const handoff = .22 + .52 * reach;
  const frost = `blur(${Math.min(10, 12 / dpr)}px)`;
  const accelerate = 'cubic-bezier(.35, 0, .7, .46)';
  // Match the two curves' velocity at the join even when the pixel cap
  // shortens the distance covered by the first segment.
  const slope = (1 - .46) / (1 - .7) * reach / handoff;
  const settle = `cubic-bezier(.26, ${.26 * slope * (1 - handoff) / (1 - reach)}, .24, 1)`;
  return [
    glass.animate([
      { transform: start, easing: accelerate },
      { transform: 'none', offset: handoff }, { transform: 'none' },
    ], timing),
    backdrop.animate([
      clipFrame(panel, viewport, radius, 0, accelerate),
      clipFrame(limit, viewport, radius, handoff, settle),
      clipFrame(viewport, viewport, 0, 1),
    ], timing),
    // Increase blur alongside the album alpha. Hold the glass until
    // the cover reaches its resting alpha, then stop sampling altogether.
    glass.animate([
      { opacity: 0, backdropFilter: 'blur(1px)' },
      { opacity: 1, offset: .14 },
      { backdropFilter: frost, offset: handoff * .82 },
      { opacity: 1, backdropFilter: frost, offset: handoff },
      { opacity: 0, backdropFilter: frost, offset: handoff + .05 },
      { opacity: 0, backdropFilter: 'none', offset: handoff + .06 },
      { opacity: 0, backdropFilter: 'none' },
    ], timing),
    backdrop.animate([
      { opacity: 0, easing: 'ease-in-out' }, { opacity: 1, offset: handoff }, { opacity: 1 },
    ], timing),
  ];
}

function clearThumbnail(this: HTMLImageElement) {
  this.style.removeProperty('background');
}

function startFlight(root: HTMLElement, entering: boolean, onEnd: () => void) {
  const bar = root.parentElement?.querySelector<HTMLElement>('.main-controlbar');
  const backdrop = root.querySelector<HTMLElement>('.focus-backdrop');
  const controls = root.querySelector<HTMLElement>('.windows-focus-glass, .focus-controls-reveal');
  const stage = root.querySelector<HTMLElement>('.focus-cover-stage');
  const art = stage?.querySelector('img');
  const meta = root.querySelector<HTMLElement>('.focus-track-meta');
  const title = meta?.querySelector('h1');
  const artist = meta?.querySelector('h1 + p');
  if (!bar || !backdrop || !controls || !stage || !art || !meta || !title || !artist) return;
  if (document.hidden || typeof stage.animate !== 'function') return;
  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  if (reduced.matches) return;

  // Animate the final nodes in place. Their layout, text wrapping, shadows and
  // image resolution are then identical on either side of animation cleanup.
  const source = readControlbar(bar);
  const panel = bar.getBoundingClientRect();
  const panelRadius = bar.hasAttribute('data-native-controlbar')
    ? Math.min(22, panel.height / 2)
    : parseFloat(getComputedStyle(bar).borderTopLeftRadius) || 0;
  const viewport = root.getBoundingClientRect();
  const target = stage.getBoundingClientRect();
  const labels = meta.getBoundingClientRect();
  if (!source?.cover.width || !target.width || !labels.width) return;
  const from = source.cover;
  const scale = from.width / target.width;
  const radius = getComputedStyle(stage).borderTopLeftRadius;
  const portrait = root.dataset['focusLayout'] === 'portrait';
  const dx = from.left - target.left;
  const dy = from.top - target.top;

  const drop = portrait ? 0 : from.bottom - source.title.rect.top + labels.top - target.bottom;
  const titleFlight = labelFrames(title, source.title, target, drop);
  const artistFlight = labelFrames(artist, source.artist, target, drop);
  const glass = document.createElement('div');
  glass.className = 'focus-expanding-glass';
  glass.setAttribute('aria-hidden', 'true');
  root.before(glass);

  // Never drop the fallback on the last frame if the full cover is still
  // loading. It lives on the same image, including its playback zoom.
  const thumbnail = bar.querySelector<HTMLImageElement>('.player-track-cover img');
  if (!art.naturalWidth && thumbnail?.naturalWidth) {
    art.style.background = `center / cover url(${JSON.stringify(thumbnail.currentSrc)})`;
    art.addEventListener('load', clearThumbnail, { once: true });
  }

  const centerX = dx + (from.width - target.width) / 2;
  const centerY = dy + (from.height - target.height) / 2;
  const travel = stage.animate([
    { transform: `translate(${centerX}px, ${centerY}px) scale(${scale})`,
      borderRadius: `${source.radius / scale}px` },
    { borderRadius: `${(source.radius + parseFloat(radius)) / (1 + scale)}px`, offset: .5 },
    { transform: 'none', borderRadius: radius },
  ], movement);
  const animations = [
    travel,
    // Keep the overlay visible on reverse without clipping the Windows glass
    // controls or changing their backdrop root at the end of the reveal.
    root.animate([{ visibility: 'visible' }, { visibility: 'visible' }], timing),
    ...revealBackdrop(glass, backdrop, panel, viewport, panelRadius),
    fade(stage, 0, .08),
    art.animate([{ scale: '1' }, {}], movement),
    title.animate(titleFlight.frames, movement),
    artist.animate(artistFlight.frames, movement),
    fade(meta, 0, .14),
    bar.animate([
      { opacity: 1, visibility: 'visible' },
      { opacity: 0, visibility: 'hidden', offset: .14 },
      { opacity: 0, visibility: 'hidden' },
    ], timing),
  ];
  // An idle Windows bar can already be hidden when closing. Don't flash it
  // back on just to fade it out. Native controls sample their wrapper's alpha.
  if (!controls.classList.contains('windows-focus-glass') ||
      root.querySelector('[data-focus-controls-visible="true"]')) {
    // Let the landscape labels clear the bottom controls on their way up.
    animations.push(fade(controls, portrait ? .37 : .47, .9));
  }
  if (titleFlight.reveal.length) animations.push(title.animate(titleFlight.reveal, movement));
  if (artistFlight.reveal.length) animations.push(artist.animate(artistFlight.reveal, movement));
  const album = meta.children[2];
  if (album) animations.push(album.animate(artistFlight.frames, movement), fade(album, .68, .93));
  const lyrics = root.querySelector('.focus-lyrics-viewport, .focus-empty-lyrics');
  if (lyrics) animations.push(fade(lyrics, portrait ? .64 : .51, .89));

  const events = new AbortController();
  const { signal } = events;
  const cancel = () => {
    events.abort();
    animations.forEach(animation => animation.cancel());
    glass.remove();
    onEnd();
  };
  // All elements share the same timeline, including mid-gesture reversals.
  const reverse = () => animations.forEach(animation => animation.reverse());
  if (!entering) reverse();
  travel.addEventListener('finish', cancel, { signal });
  window.addEventListener('resize', cancel, { signal });
  document.addEventListener('visibilitychange', cancel, { signal });
  reduced.addEventListener('change', cancel, { signal });
  return { cancel, reverse };
}

/** Follow presentation, not individual keyboard, menu or player-button intents. */
export function useFocusCoverTransition(
  overlay: RefObject<HTMLElement>, trackId: string | undefined, presented: boolean, enabled: boolean,
) {
  const previous = useRef(presented);
  const flight = useRef<ReturnType<typeof startFlight>>();
  useLayoutEffect(() => () => flight.current?.cancel(), [trackId, enabled]);
  useLayoutEffect(() => {
    if (previous.current === presented) return;
    previous.current = presented;
    if (!enabled) return;
    if (flight.current) {
      flight.current.reverse();
    } else if (overlay.current) {
      flight.current = startFlight(overlay.current, presented, () => { flight.current = undefined; });
    }
  }, [overlay, trackId, presented, enabled]);
}

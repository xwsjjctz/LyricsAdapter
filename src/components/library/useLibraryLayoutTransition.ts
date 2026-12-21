import { useCallback, useLayoutEffect, useRef, useState, type RefObject } from 'react';
import type { LibraryMode } from '../../services/storage/settingsManager';

// Compress the entire 2.28 s film cue, including fades and the thumbnail
// handoff. Each poster still travels for 75.8% and starts 2.2% later.
const TIMELINE = 1000;
const filmTime = (ms: number) => ms * TIMELINE / 2280;
const TRAVEL = TIMELINE * .758;
const STAGGER = TIMELINE * .022;
const REDUCED = '(prefers-reduced-motion: reduce)';

// Sample the film's quintic smoothstep once, then let Chromium interpolate
// on the compositor. No JS frame loop or animated layout properties.
function curve(value: number) {
  const t = Math.max(0, Math.min(1, value));
  return t ** 3 * (10 + t * (-15 + 6 * t));
}

function easing(sample: (t: number) => number) {
  return `linear(${Array.from({ length: 49 }, (_, i) => sample(i / 48).toFixed(5)).join(',')})`;
}

const move = easing(curve);
const posterLabel = easing(t => curve(curve(t) * 1.72));
const rowLabel = easing(t => curve((curve(t) - .53) / .47));
const fade = [{ opacity: 1 }, { opacity: 0 }];
const reveal = [{ opacity: 0 }, { opacity: 1 }];

function visibleCovers(view: HTMLElement, wall: boolean) {
  const viewport = view.querySelector(wall ? '.poster-wall' : '.library-track-scroll');
  const covers = new Map<string, { node: HTMLElement; rect: DOMRect; top: number }>();
  if (!viewport) return covers;
  const bounds = viewport.getBoundingClientRect();
  const selector = wall ? '.wall-tile__inner' : '.library-track-row__art';
  for (const node of viewport.querySelectorAll<HTMLElement>(selector)) {
    const id = node.closest('[data-track-id]')?.getAttribute('data-track-id');
    if (!id) continue;
    const rect = node.getBoundingClientRect();
    if (!rect.width || !rect.height || rect.bottom <= bounds.top || rect.top >= bounds.bottom) continue;
    covers.set(id, { node, rect, top: bounds.top });
  }
  return covers;
}

// Both directions use the poster as the moving artwork. Scale it uniformly
// and crop the long edge of rectangular tiles as they become square icons.
function coverFrames(tile: DOMRect, art: DOMRect): Keyframe[] {
  const dx = art.left - tile.left + (art.width - tile.width) / 2;
  const dy = art.top - tile.top + (art.height - tile.height) / 2;
  const scale = art.width / Math.min(tile.width, tile.height);
  const cropX = Math.max(0, (tile.width - tile.height) / 2);
  const cropY = Math.max(0, (tile.height - tile.width) / 2);
  return [
    { transform: 'translate(0, 0) scale(1)', clipPath: 'inset(0px 0px round 0px)', transformOrigin: 'center' },
    { transform: `translate(${dx}px, ${dy}px) scale(${scale})`,
      clipPath: `inset(${cropY}px ${cropX}px round ${6 / scale}px)`, transformOrigin: 'center' },
  ];
}

// object-fit crops the image before the tile's clip-path can reveal it.
// Give the image a fixed, centered box large enough for both crops, then
// scale it inside the moving tile as the clip closes to the short edge.
function artworkFrames(tile: DOMRect, image: HTMLImageElement | null): Keyframe[] {
  // Assume square artwork only if neither thumbnail has decoded yet.
  const width = image?.naturalWidth || 1;
  const height = image?.naturalHeight || 1;
  const fit = Math.max(tile.width / width, tile.height / height);
  const paintedSide = Math.min(width, height) * fit;
  const side = Math.min(tile.width, tile.height);
  if (paintedSide <= side) return [];

  const box = {
    width: `${Math.max(tile.width, paintedSide)}px`,
    height: `${Math.max(tile.height, paintedSide)}px`,
    maxWidth: 'none',
    left: '50%', top: '50%', translate: '-50% -50%',
  };
  return [{ ...box, scale: '1' }, { ...box, scale: String(side / paintedSide) }];
}

function morph(wall: HTMLElement, list: HTMLElement, toList: boolean) {
  const tiles = visibleCovers(wall, true);
  const rows = visibleCovers(list, false);
  const animations: Animation[] = [];
  const total = TRAVEL + Math.min(TIMELINE - TRAVEL, Math.max(0, tiles.size - 1) * STAGGER);
  // Reverse the entire timeline, including stagger and text cues.
  const play = (node: Element, frames: Keyframe[], duration: number, start = 0, timing = move) => {
    animations.push(node.animate(frames, {
      duration, delay: toList ? start : total - start - duration, easing: timing,
      fill: 'both', direction: toList ? 'normal' : 'reverse',
    }));
  };
  if (!tiles.size || !rows.size) {
    const options = { duration: filmTime(320), fill: 'both' as const };
    return [wall.animate(toList ? fade : reveal, options), list.animate(toList ? reveal : fade, options)];
  }

  const glow = wall.querySelector('.wall-glow');
  if (glow) play(glow, fade, filmTime(340));
  for (const header of list.querySelectorAll('.library-collection-header, .library-track-header')) {
    play(header, reveal, total * .59, total * .27);
  }
  const sidebar = list.querySelector<HTMLElement>('.library-collection-sidebar');
  if (sidebar?.offsetWidth) {
    play(sidebar, [{ opacity: 0, translate: '-18px 0' }, { opacity: 1, translate: '0 0' }],
      total * .5, total * .26);
  }
  // The posters keep their unique row targets. Spread the banner's own
  // thumbnails from a stack on the same reversible clock as the header.
  const body = list.querySelector('.library-body');
  if (body && getComputedStyle(body).getPropertyValue('--library-banner').trim() === '1') {
    const sleeves = body.querySelectorAll('.library-collection-header__sleeve');
    sleeves.forEach((sleeve, index) => {
      const offset = ((sleeves.length - 1) / 2 - index) * 60;
      play(sleeve, [
        { transform: `translate(${offset}%, 12%) scale(.83)` },
        { transform: 'translate(0, 0) scale(1)' },
      ], total * .54, total * .28 + index * STAGGER);
    });
  }
  // A short collection may leave part of the wall empty. Blend that strip
  // into the list surface while the artwork still covers the rest.
  play(list, reveal, filmTime(380));
  let index = 0;
  for (const [id, { node, rect }] of tiles) {
    const delay = Math.min(index++ * STAGGER, total - TRAVEL);
    const row = rows.get(id);
    if (!row) {
      play(node, [{ opacity: 1, transform: 'scale(1)' }, { opacity: 0, transform: 'scale(.8)' }],
        TRAVEL * .64, delay + TRAVEL * .14);
      continue;
    }

    play(node, coverFrames(rect, row.rect), TRAVEL, delay);
    const image = node.querySelector<HTMLImageElement>('.wall-tile__cover');
    if (image && rect.width !== rect.height) {
      const source = image.naturalWidth ? image : row.node.querySelector<HTMLImageElement>('.library-track-row__cover');
      const frames = artworkFrames(rect, source);
      if (frames.length) play(image, frames, TRAVEL, delay);
    }
    // Keep one opaque thumbnail throughout the handoff. The artwork behind
    // the moving poster only appears once the poster has reached its slot.
    play(node, fade, filmTime(115), delay + TRAVEL - filmTime(115));
    play(row.node, reveal, filmTime(80), delay + TRAVEL - filmTime(195));
    for (const label of node.querySelectorAll('.wall-tile__text, .wall-tile__scrim')) {
      play(label, fade, TRAVEL, delay, posterLabel);
    }

    // Keep the film's fixed text column. Limit the last stretch of vertical
    // motion so the scroll viewport never cuts through the current-row band.
    const line = row.node.closest('.library-track-row');
    if (line) {
      const drift = Math.max(-32, Math.min(32, rect.top - row.rect.top));
      const y = row.rect.top - row.top < 32 ? Math.max(0, drift) : drift;
      play(line, [
        { transform: `translateY(${y}px)` },
        { transform: 'translateY(0)' },
      ], TRAVEL, delay);
      play(line, reveal, TRAVEL, delay, rowLabel);
    }
  }
  for (const [id, { node }] of rows) {
    const line = node.closest('.library-track-row');
    if (line && !tiles.has(id)) play(line, reveal, total * .32, total * .62);
  }
  return animations;
}

interface Snapshot {
  view: HTMLElement;
  scroller: HTMLElement;
  top: number;
  sidebarTop: number;
  source: string;
  target: LibraryMode;
}

export function useLibraryLayoutTransition(
  container: RefObject<HTMLElement>, layout: LibraryMode, source: string, enabled: boolean,
) {
  const [anchor, setAnchor] = useState<string>();
  const pending = useRef<Snapshot | null>(null);
  const running = useRef<{ cancel: () => void; start: () => void } | null>(null);

  const prepare = useCallback((target: LibraryMode) => {
    running.current?.cancel();
    pending.current = null;
    const view = container.current?.firstElementChild;
    const scroller = view?.querySelector<HTMLElement>('.poster-wall, .library-track-scroll');
    if (!enabled || target === layout || !(view instanceof HTMLElement) || !scroller) {
      setAnchor(undefined);
      return;
    }
    // Offsets refer to very different songs in a grid and a list. Carry the
    // first substantially visible song across, even with reduced motion.
    const bounds = scroller.getBoundingClientRect();
    const first = Array.from(scroller.querySelectorAll('[data-track-id]')).find(item => {
      const rect = item.getBoundingClientRect();
      return rect.top + rect.height / 2 >= bounds.top && rect.top < bounds.bottom;
    });
    setAnchor(first?.getAttribute('data-track-id') ?? undefined);
    if (!first || typeof view.animate !== 'function' || document.hidden || window.matchMedia(REDUCED).matches) return;
    const sidebarTop = view.querySelector('.library-collection-sidebar__scroll')?.scrollTop ?? 0;
    pending.current = { view, scroller, top: scroller.scrollTop, sidebarTop, source, target };
  }, [container, enabled, layout, source]);

  useLayoutEffect(() => {
    const snapshot = pending.current;
    pending.current = null;
    const host = container.current;
    const next = host?.firstElementChild;
    if (!snapshot || !enabled || snapshot.source !== source || snapshot.target !== layout ||
        !host || !(next instanceof HTMLElement) || snapshot.view.isConnected) return;

    // React already unmounted the outgoing tree (no live effects or second
    // virtualizer). Keep its painted nodes as an inert sibling for one flight.
    const toList = layout === 'list';
    const layer = document.createElement('div');
    layer.inert = true;
    layer.setAttribute('aria-hidden', 'true');
    layer.style.cssText = 'position:absolute;inset:0;overflow:hidden;pointer-events:none;isolation:isolate';
    layer.append(snapshot.view);
    if (toList) host.after(layer);
    else host.before(layer);
    snapshot.scroller.scrollTop = snapshot.top;
    const sidebar = snapshot.view.querySelector('.library-collection-sidebar__scroll');
    if (sidebar) sidebar.scrollTop = snapshot.sidebarTop;
    host.style.isolation = 'isolate';
    // Only hide our incoming view, leaving the slot transition's styles alone.
    next.style.opacity = '0';

    const reduced = window.matchMedia(REDUCED);
    const events = new AbortController();
    const { signal } = events;
    let frame = 0;
    let animations: Animation[] = [];
    const cancel = () => {
      if (signal.aborted) return;
      events.abort();
      clearTimeout(timeout);
      cancelAnimationFrame(frame);
      animations.forEach(animation => animation.cancel());
      layer.remove();
      next.style.removeProperty('opacity');
      host.style.removeProperty('isolation');
      running.current = null;
    };
    const start = () => {
      if (frame || signal.aborted) return;
      // Wait for the virtual window to commit the restored/located rows.
      frame = requestAnimationFrame(() => {
        frame = requestAnimationFrame(() => {
          next.style.removeProperty('opacity');
          animations = toList ? morph(snapshot.view, next, true) : morph(next, snapshot.view, false);
          host.addEventListener('scroll', cancel, { capture: true, signal });
          void Promise.all(animations.map(animation => animation.finished)).then(cancel, cancel);
        });
      });
    };
    // A pending cross-source locate or a missing list must never hold the UI.
    const timeout = window.setTimeout(cancel, TIMELINE + 600);
    running.current = { cancel, start };
    window.addEventListener('resize', cancel, { signal });
    window.addEventListener('wheel', cancel, { passive: true, signal });
    window.addEventListener('pointerdown', cancel, { capture: true, signal });
    document.addEventListener('visibilitychange', cancel, { signal });
    reduced.addEventListener('change', cancel, { signal });
    if (!toList) start();
    return cancel;
  }, [container, layout, source, enabled]);

  const listPositioned = useCallback(() => running.current?.start(), []);
  return { prepare, listPositioned, anchor };
}

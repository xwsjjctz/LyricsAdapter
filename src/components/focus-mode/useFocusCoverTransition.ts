import { useLayoutEffect, useRef, type RefObject } from 'react';
import { BACKDROP_ALPHA_EXIT_DURATION_MS } from './focusBackdropAlpha';

const timing = { duration: BACKDROP_ALPHA_EXIT_DURATION_MS, fill: 'both' } as const;
const movement = { ...timing, easing: 'cubic-bezier(.45, 0, .16, 1)' };

function fade(element: Element, start: number, end: number, show = true) {
  const from = show ? 0 : 1;
  const to = 1 - from;
  return element.animate([
    { opacity: from }, { opacity: from, offset: start }, { opacity: to, offset: end }, { opacity: to },
  ], timing);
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
      text: new DOMRect(rect.left + 70, center - 21, width, 38),
      titleFont: '600 12.5px/18px -apple-system, sans-serif',
      artistFont: '400 10.5px/16px -apple-system, sans-serif',
    };
  }
  const cover = bar.querySelector<HTMLElement>('.player-track-cover');
  const text = bar.querySelector<HTMLElement>('.player-track-text');
  const title = text?.querySelector('.player-track-title');
  const artist = text?.querySelector('.player-track-artist');
  if (!cover || !text || !title || !artist) return;
  return {
    cover: cover.getBoundingClientRect(), radius: parseFloat(getComputedStyle(cover).borderTopLeftRadius) || 0,
    text: text.getBoundingClientRect(), titleFont: getComputedStyle(title).font, artistFont: getComputedStyle(artist).font,
  };
}

function startFlight(root: HTMLElement, entering: boolean, onEnd: () => void) {
  const bar = root.parentElement?.querySelector<HTMLElement>('.main-controlbar');
  const column = root.querySelector<HTMLElement>('.focus-artwork-column');
  const stage = column?.querySelector<HTMLElement>('.focus-cover-stage');
  const art = stage?.querySelector('img');
  const meta = column?.querySelector<HTMLElement>('.focus-track-meta');
  if (!bar || !column || !stage || !art || !meta || document.hidden || typeof stage.animate !== 'function') return;
  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  if (reduced.matches) return;

  // Read both layouts before writing. The page is still offscreen on entry;
  // the shared elements travel to its resting position, not its current one.
  const source = readControlbar(bar);
  const overlay = root.getBoundingClientRect();
  const target = stage.getBoundingClientRect();
  const labels = meta.getBoundingClientRect();
  if (!source?.cover.width || !target.width || !labels.width) return;
  const from = source.cover;
  const scale = from.width / target.width;
  const zoom = art.getBoundingClientRect().width / target.width;
  const radius = getComputedStyle(stage).borderTopLeftRadius;
  const portrait = root.dataset['focusLayout'] === 'portrait';
  const dx = from.left - (target.left - overlay.left);
  const dy = from.top - (target.top - overlay.top);
  const textX = labels.left - overlay.left;
  const textY = labels.top - overlay.top;

  const layer = document.createElement('div');
  layer.className = 'focus-player-flight';
  layer.setAttribute('aria-hidden', 'true');
  layer.dataset['focusLayout'] = portrait ? 'portrait' : 'landscape';
  const cover = document.createElement('div');
  cover.className = 'focus-cover-flight';
  // Use the already decoded thumbnail if the larger artwork is still loading.
  const thumbnail = bar.querySelector<HTMLImageElement>('.player-track-cover img');
  const artwork = !art.naturalWidth && thumbnail?.naturalWidth ? thumbnail : art;
  const image = artwork.cloneNode(false) as HTMLImageElement;
  image.className = 'size-full object-cover';
  image.alt = '';
  cover.append(image);
  Object.assign(cover.style, {
    left: `${target.left - overlay.left}px`, top: `${target.top - overlay.top}px`, width: `${target.width}px`,
  });

  // Never scale a scrolling marquee or reflow a line mid-flight. The compact
  // pair gives way to an independently typeset copy of the final metadata.
  const compact = document.createElement('div');
  compact.className = 'focus-flight-compact';
  Object.assign(compact.style, {
    left: `${source.text.left}px`, top: `${source.text.top}px`,
    width: `${source.text.width}px`, height: `${source.text.height}px`,
  });
  const expanded = meta.cloneNode(true) as HTMLElement;
  Object.assign(expanded.style, {
    position: 'absolute', margin: '0', left: `${textX}px`, top: `${textY}px`, width: `${labels.width}px`,
    transformOrigin: portrait ? 'top left' : 'top center',
  });
  for (const [index, font] of [source.titleFont, source.artistFont].entries()) {
    const line = document.createElement('div');
    line.textContent = meta.children[index]?.textContent ?? '';
    line.style.font = font;
    compact.append(line);
  }
  layer.append(compact, expanded, cover);
  root.after(layer);

  const travel = cover.animate([
    { transform: `translate(${dx}px, ${dy}px) scale(${scale})`, borderRadius: `${source.radius / scale}px` },
    { borderRadius: `${(source.radius + parseFloat(radius)) / (1 + scale)}px`, offset: .5 },
    { transform: 'translate(0, 0) scale(1)', borderRadius: radius },
  ], movement);
  // In portrait both layouts are side-by-side. In landscape let the small
  // labels clear the growing cover before revealing the centred text below it.
  const labelX = source.text.left - textX;
  const labelY = source.text.top - textY;
  const outgoingX = portrait ? -labelX : target.width - from.width - dx;
  const incomingX = portrait ? labelX : dx + (from.width - target.width) / 2;
  const incomingY = portrait ? labelY : from.bottom + 12 - textY;
  const animations = [
    travel,
    image.animate([{ transform: 'scale(1)' }, { transform: `scale(${zoom})` }], movement),
    compact.animate([
      { transform: 'translate(0, 0)' },
      { transform: `translate(${outgoingX}px, ${-labelY}px) scale(1.35)` },
    ], movement),
    fade(compact, .28, .37, false),
    expanded.animate([
      { transform: `translate(${incomingX}px, ${incomingY}px) scale(.65)` },
      { transform: 'translate(0, 0) scale(1)' },
    ], movement),
    fade(expanded, .32, .44),
    bar.animate([
      { opacity: 1, visibility: 'visible' },
      { opacity: 0, visibility: 'hidden', offset: .14 },
      { opacity: 0, visibility: 'hidden' },
    ], timing),
    fade(column, .93, .97),
    layer.animate([
      { opacity: 0, backgroundColor: 'transparent' },
      { opacity: 1, offset: .08 },
      { backgroundColor: 'rgb(0 0 0 / .28)', offset: .24 },
      { backgroundColor: 'transparent', offset: .64 },
      { opacity: 1, offset: .97 }, { opacity: 0 },
    ], timing),
  ];
  const album = expanded.children[2];
  if (album) animations.push(fade(album, .58, .93));
  const lyrics = root.querySelector('.focus-lyrics-viewport, .focus-empty-lyrics');
  if (lyrics) animations.push(fade(lyrics, .38, .9));

  const events = new AbortController();
  const { signal } = events;
  const cancel = () => {
    events.abort();
    animations.forEach(animation => animation.cancel());
    layer.remove();
    onEnd();
  };
  const reverse = (opening: boolean) => {
    // CSS shortens a reversed transition by *eased* progress, whereas WAAPI
    // retraces elapsed time. Keep the page from lagging behind the returning bar.
    const elapsed = Number(travel.currentTime);
    const remaining = opening ? timing.duration - elapsed : elapsed;
    if (remaining <= 0) return cancel();
    const content = root.querySelector('.focus-mode-content');
    for (const transition of [...root.getAnimations(), ...(content?.getAnimations() ?? [])]) {
      if (transition instanceof CSSTransition && transition.effect) {
        transition.effect.updateTiming({ duration: remaining });
      }
    }
    animations.forEach(animation => animation.reverse());
  };
  if (!entering) animations.forEach(animation => animation.reverse());
  travel.addEventListener('finish', cancel, { signal });
  image.addEventListener('error', cancel, { signal });
  window.addEventListener('resize', cancel, { signal });
  document.addEventListener('visibilitychange', cancel, { signal });
  reduced.addEventListener('change', cancel, { signal });
  return { cancel, reverse };
}

/** Follow presentation, not individual keyboard, menu or player-button intents. */
export function useFocusCoverTransition(overlay: RefObject<HTMLElement>, trackId: string | undefined, presented: boolean) {
  const previous = useRef(presented);
  const flight = useRef<ReturnType<typeof startFlight>>();
  useLayoutEffect(() => () => flight.current?.cancel(), [trackId]);
  useLayoutEffect(() => {
    if (previous.current === presented) return;
    previous.current = presented;
    if (flight.current) {
      flight.current.reverse(presented);
    } else if (overlay.current && trackId) {
      flight.current = startFlight(overlay.current, presented, () => { flight.current = undefined; });
    }
  }, [overlay, trackId, presented]);
}

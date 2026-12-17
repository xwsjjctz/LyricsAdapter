import { useLayoutEffect, type RefObject } from 'react';

interface Pose {
  x: number;
  y: number;
  size: number;
  tilt: number;
  // Percentages keep the corners proportional as the image scales.
  corners: number[];
}

const radius = (pose: Pose) => pose.corners.map(value => `${value}%`).join(' ');

function frames(from: Pose, to: Pose): Keyframe[] {
  return [
    { translate: `${from.x - to.x}px ${from.y - to.y}px`, scale: String(from.size / to.size),
      rotate: `${from.tilt}deg`, borderRadius: radius(from) },
    { translate: '0px 0px', scale: '1', rotate: `${to.tilt}deg`, borderRadius: radius(to) },
  ];
}

/** Measure the untransformed slots. Only their images move, so later native
 * resize events can correct the landing point without restarting the flight. */
function measure(body: HTMLElement, art: HTMLElement) {
  const covers = new Map<HTMLElement, Pose>();
  const sleeves = art.querySelectorAll<HTMLElement>('.library-collection-header__sleeve');
  for (const slot of sleeves.length ? sleeves : [art]) {
    const rect = slot.getBoundingClientRect();
    if (!rect.width) continue;
    const style = getComputedStyle(slot);
    covers.set(slot, {
      x: rect.left + rect.width / 2, y: rect.top + rect.height / 2, size: rect.width,
      tilt: parseFloat(style.getPropertyValue('--tilt')) || 0,
      corners: [style.borderTopLeftRadius, style.borderTopRightRadius,
        style.borderBottomRightRadius, style.borderBottomLeftRadius].map(value =>
        (parseFloat(value) || 0) * (value.endsWith('%') ? 1 : 100 / rect.width)),
    });
  }
  return { banner: getComputedStyle(body).getPropertyValue('--library-banner').trim() === '1', covers };
}

export function useLibraryBannerTransition(ref: RefObject<HTMLElement>, enabled: boolean) {
  useLayoutEffect(() => {
    const body = ref.current;
    if (!enabled || !body || typeof body.animate !== 'function') return;
    const art = body.querySelector<HTMLElement>('.library-collection-header__art');
    if (!art) return;
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
    const flights = new Map<HTMLElement, { from: Pose; animation: Animation }>();
    const animations: Animation[] = [];
    let last = measure(body, art);
    const cancel = () => {
      animations.splice(0).forEach(animation => animation.cancel());
      flights.clear();
      delete body.dataset['movingCovers'];
    };

    const update = () => {
      const previous = last;
      last = measure(body, art);
      if (document.hidden || reduced.matches) return cancel();
      if (last.banner === previous.banner) {
        for (const [slot, { from, animation }] of flights) {
          const to = last.covers.get(slot);
          if (to && animation.effect instanceof KeyframeEffect) animation.effect.setKeyframes(frames(from, to));
        }
        return;
      }

      // A reversal starts at the last painted pose, even if the new CSS
      // layout has already moved the slots to the opposite edge.
      for (const [slot, { from, animation }] of flights) {
        const to = previous.covers.get(slot);
        const t = animation.effect?.getComputedTiming().progress;
        if (!to || t == null) continue;
        for (const key of ['x', 'y', 'size', 'tilt'] as const) to[key] = from[key] + (to[key] - from[key]) * t;
        to.corners = to.corners.map((end, i) => from.corners[i]! * (1 - t) + end * t);
      }
      cancel();
      for (const [slot, to] of last.covers) {
        const from = previous.covers.get(slot);
        const image = slot.querySelector('img');
        if (!from || !image) continue;
        const animation = image.animate(frames(from, to), {
          duration: 560, easing: 'cubic-bezier(.35,0,.15,1)', fill: 'both',
        });
        flights.set(slot, { from, animation });
        animations.push(animation);
      }
      if (flights.size) body.dataset['movingCovers'] = '';
      const sidebar = body.closest('.library-view')?.querySelector('.library-collection-sidebar');
      if (last.banner && sidebar) {
        animations.push(sidebar.animate([
          { opacity: 0, translate: '-18px 0' }, { opacity: 1, translate: '0 0' },
        ], { duration: 320, easing: 'ease-out' }));
      }
      for (const node of body.querySelectorAll('.library-collection-header__text, .library-body__songs')) {
        const label = node.classList.contains('library-collection-header__text');
        animations.push(node.animate([
          { opacity: label ? 0 : .4, translate: label ? '0 8px' : last.banner ? '0 24px' : '0 -24px' },
          { opacity: 1, translate: '0 0' },
        ], { duration: 360, delay: label ? 155 : 0, fill: 'backwards', easing: 'ease-out' }));
      }
      const current = animations[0];
      void Promise.allSettled(animations.map(a => a.finished)).then(() => {
        if (animations[0] === current) cancel();
      });
    };
    const observer = new ResizeObserver(update);
    observer.observe(body);
    observer.observe(art);
    // Importing the fourth track or reordering can replace sleeves without
    // resizing the portrait mosaic. Release their old positions immediately.
    const artworkChanges = new MutationObserver(() => {
      cancel();
      last = measure(body, art);
    });
    artworkChanges.observe(art, { childList: true, subtree: true });
    reduced.addEventListener('change', cancel);
    document.addEventListener('visibilitychange', cancel);
    return () => {
      observer.disconnect();
      artworkChanges.disconnect();
      reduced.removeEventListener('change', cancel);
      document.removeEventListener('visibilitychange', cancel);
      cancel();
    };
  }, [ref, enabled]);
}

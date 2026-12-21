import { useLayoutEffect, useState, type RefObject } from 'react';
import { flushSync } from 'react-dom';

const PORTRAIT_QUERY = '(orientation: portrait)';
const EASE = 'cubic-bezier(.45, 0, .16, 1)';

function stageBounds(root: HTMLElement, cover: HTMLElement) {
  const frame = root.getBoundingClientRect();
  const rect = cover.getBoundingClientRect();
  return new DOMRect(rect.left - frame.left, rect.top - frame.top, rect.width, rect.height);
}

function coverFrames(from: DOMRect, to: DOMRect): Keyframe[] {
  const x = from.left - to.left + (from.width - to.width) / 2;
  const y = from.top - to.top + (from.height - to.height) / 2;
  return [
    { transform: `translate(${x}px, ${y}px) scale(${from.width / to.width})` },
    { transform: 'translate(0, 0) scale(1)' },
  ];
}

function animateLayout(root: HTMLElement, cover: HTMLElement, from: DOMRect, portrait: boolean) {
  // The native resize can continue past the orientation breakpoint. Measure
  // the untransformed slot so the moving stage never feeds back into its target.
  const slot = cover.parentElement;
  if (!slot || !from.width) return;
  let to = stageBounds(root, slot);
  if (!to.width) return;
  const move = cover.animate(coverFrames(from, to), { duration: 720, easing: EASE });
  const animations = [move];
  const retarget = () => {
    const next = stageBounds(root, slot);
    if (!next.width || (next.x === to.x && next.y === to.y && next.width === to.width)) return;
    to = next;
    // Keep the original clock and easing, even across several resize events.
    if (move.effect instanceof KeyframeEffect) move.effect.setKeyframes(coverFrames(from, to));
  };

  // The lines wrap and change their active-line anchor. Let them settle
  // under the fade instead of stretching glyphs or cloning the lyric player.
  const reveal = (selector: string, offset: string, delay: number) => {
    const element = root.querySelector<HTMLElement>(selector);
    if (!element) return;
    animations.push(element.animate([
      { opacity: 0, transform: `translate(${offset})` },
      { opacity: 1, transform: 'translate(0, 0)' },
    ], { delay, duration: 410, fill: 'backwards', easing: 'cubic-bezier(.2, .7, .2, 1)' }));
  };
  reveal('.focus-track-meta', portrait ? '-16px, 0' : '0, -14px', 310);
  reveal('.focus-lyrics-viewport, .focus-empty-lyrics', portrait ? '20px, -16px' : '-28px, 14px', 255);
  return { animations, retarget };
}

/** Only animate a change of orientation, never a resize within one layout. */
export function useFocusPortraitLayout(overlay: RefObject<HTMLElement>, visible: boolean): boolean {
  const [portrait, setPortrait] = useState(() =>
    typeof window !== 'undefined' && window.matchMedia(PORTRAIT_QUERY).matches);

  useLayoutEffect(() => {
    const query = window.matchMedia(PORTRAIT_QUERY);
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
    let active: ReturnType<typeof animateLayout>;
    const root = overlay.current;
    const cover = root?.querySelector<HTMLElement>('.focus-cover-stage');
    // A single large resize can change vw units and the compact desktop
    // breakpoint before matchMedia runs. Remember the last painted bounds
    // after layout, without forcing reflow in resize or playback handlers.
    let lastBounds: DOMRect | undefined;
    const remember = () => {
      if (reduced.matches || !visible || !root || !cover?.isConnected) return;
      if (active) active.retarget();
      // The same stage may still be flying in from the player bar. Remember
      // its resting slot, not a transient transform from the first frame.
      else lastBounds = stageBounds(root, cover.parentElement ?? cover);
    };
    const observer = visible && root ? new ResizeObserver(remember) : null;
    if (root) observer?.observe(root);
    const cancel = () => {
      active?.animations.forEach(animation => animation.cancel());
      active = undefined;
      lastBounds = undefined;
    };
    const update = () => {
      // Read the in-flight bounds before cancelling on a quick reversal.
      const from = root && visible && !document.hidden && !reduced.matches && typeof cover?.animate === 'function'
        ? lastBounds ?? stageBounds(root, cover) : null;
      cancel();
      // matchMedia fires outside React. Commit both responsive CSS and the
      // lyric anchor before the browser paints the new window dimensions.
      flushSync(() => setPortrait(query.matches));
      if (root && cover?.isConnected && from) {
        const current = animateLayout(root, cover, from, query.matches);
        if (!current) return;
        active = current;
        // A later track may drop the entire lyrics viewport. Release the
        // targets promptly without clearing a newer reversal's animations.
        void Promise.allSettled(current.animations.map(animation => animation.finished)).then(() => {
          if (active !== current) return;
          active = undefined;
          remember();
        });
      }
    };
    setPortrait(query.matches);
    query.addEventListener('change', update);
    reduced.addEventListener('change', cancel);
    document.addEventListener('visibilitychange', cancel);
    return () => {
      cancel();
      observer?.disconnect();
      query.removeEventListener('change', update);
      reduced.removeEventListener('change', cancel);
      document.removeEventListener('visibilitychange', cancel);
    };
  }, [overlay, visible]);

  return portrait;
}

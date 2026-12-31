import { useEffect, useState } from 'react';

export const FOCUS_MODE_BASE_WIDTH = 1200;
export const FOCUS_MODE_BASE_HEIGHT = 800;
export const FOCUS_MODE_MAX_SCALE = 1.35;
// The artwork keeps its original top and bottom spacing. Only the lyric
// viewport extends through the bottom inset, with its singing line held still.
export const FOCUS_TOP = 48;
export const FOCUS_BOTTOM = 96;
export const LANDSCAPE_LYRIC_ANCHOR = 0.46;

export function calculateFocusModeScale(width: number, height: number): number {
  if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) return 1;

  const viewportScale = Math.min(
    width / FOCUS_MODE_BASE_WIDTH,
    height / FOCUS_MODE_BASE_HEIGHT,
  );
  const clampedScale = Math.max(1, Math.min(FOCUS_MODE_MAX_SCALE, viewportScale));
  return Math.round(clampedScale * 1000) / 1000;
}

export function landscapeLyricAnchor(height: number, scale: number): number {
  const viewport = height - FOCUS_TOP * scale;
  if (viewport <= 0) return LANDSCAPE_LYRIC_ANCHOR;
  return LANDSCAPE_LYRIC_ANCHOR * Math.max(0, viewport - FOCUS_BOTTOM * scale) / viewport;
}

function readViewport() {
  const height = typeof window === 'undefined' ? FOCUS_MODE_BASE_HEIGHT : window.innerHeight;
  const scale = typeof window === 'undefined' ? 1 : calculateFocusModeScale(window.innerWidth, height);
  return { scale, landscapeAnchor: landscapeLyricAnchor(height, scale) };
}

export function useFocusModeLayout() {
  const [layout, setLayout] = useState(readViewport);

  useEffect(() => {
    let resizeFrame: number | null = null;

    const updateLayout = () => {
      resizeFrame = null;
      const next = readViewport();
      setLayout(current => current.scale === next.scale && current.landscapeAnchor === next.landscapeAnchor ? current : next);
    };

    const handleResize = () => {
      if (resizeFrame === null) resizeFrame = window.requestAnimationFrame(updateLayout);
    };

    window.addEventListener('resize', handleResize);
    return () => {
      window.removeEventListener('resize', handleResize);
      if (resizeFrame !== null) window.cancelAnimationFrame(resizeFrame);
    };
  }, []);

  return layout;
}

import { useEffect, useId, useState, type CSSProperties, type RefObject } from 'react';
import { getDesktopAPI } from '../../services/desktopAdapter';
import lensUrl from '../../../../../assets/glass-lens.png';
import '../../styles/liquidGlass.css';

type Material = keyof typeof OPTICS;
interface Geometry { width: number; height: number; padding: number; map: string }

/**
 * frost/rim: backdrop blur inside the glass and at its edge; depth: how
 * far the refracting edge pulls the backdrop inward. Liquid Glass
 * frosts its interior, while the rim stays clear enough to show the bend.
 */
const OPTICS = {
  sheet: { frost: 20, rim: 2, depth: 7, saturation: 1.4 },
  switcher: { frost: 6, rim: 1, depth: 7, saturation: 1.25 },
  regular: { frost: 12, rim: 2, depth: 12, saturation: 1.4 },
  clear: { frost: 3, rim: .75, depth: 18, saturation: 1.25 },
} as const;

// scripts/generateGlassLens.cpp bakes the optical profiles offline. Stretch
// only the straight sections, never the corners or the two-pixel guard band.
const tileY = { 8: 0, 22: 53, 24: 106 } as const;
type Radius = keyof typeof tileY;
let atlas: HTMLImageElement | undefined;
async function lensMap(width: number, height: number, radius: Radius, padding: number) {
  if (!atlas) {
    atlas = new Image();
    atlas.src = lensUrl;
  }
  await atlas.decode();
  const canvas = document.createElement('canvas');
  canvas.width = width + padding * 2;
  canvas.height = height + padding * 2;
  const context = canvas.getContext('2d');
  if (!context) throw new Error('Canvas unavailable');
  context.fillStyle = 'rgb(128, 128, 0)';
  context.fillRect(0, 0, canvas.width, canvas.height);
  context.imageSmoothingEnabled = false;
  const side = radius + 2;
  const slices = (size: number) => [
    [0, side, padding - 2, side],
    [side, 1, padding + radius, size - 2 * radius],
    [side + 1, side, padding + size - radius, side],
  ] as const;
  for (const [sx, sw, dx, dw] of slices(width)) {
    for (const [sy, sh, dy, dh] of slices(height)) {
      if (dw && dh) context.drawImage(atlas, sx, tileY[radius] + sy, sw, sh, dx, dy, dw, dh);
    }
  }
  // PNG encoding must not block opening a panel. Store only the encoded
  // geometry, never a live canvas, screenshot or album artwork.
  return new Promise<string>((resolve, reject) => {
    canvas.toBlob(blob => {
      if (!blob) return reject(new Error('Lens encoding failed'));
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result as string);
      reader.onerror = () => reject(reader.error);
      reader.readAsDataURL(blob);
    });
  });
}

// Bound the cache to one entry per surface, including pending work on remount.
const lenses = new Map<Material | 'volume', { width: number; height: number; map: Promise<string> }>();

/** AppKit owns these surfaces on macOS. Keep their existing DOM controls,
 * keyboard focus and real-time Chromium backdrop together on Windows. */
export function useWindowsPanelGlass(ref: RefObject<HTMLElement | null>, open: boolean, material: 'sheet' | 'switcher') {
  const enabled = open && getDesktopAPI()?.platform === 'win32';
  const glass = useLiquidGlass(ref, enabled, material, 8);
  return { ...glass, className: enabled ? ' liquid-glass windows-panel-glass' : '' };
}

/** Chromium samples the live backdrop. This map is rebuilt only when geometry changes. */
export function useLiquidGlass(ref: RefObject<HTMLElement | null>, enabled: boolean, material: Material, radius: Radius) {
  const id = `glass-${useId().replace(/:/g, '')}`;
  const [geometry, setGeometry] = useState<Geometry | null>(null);
  const optics = OPTICS[material];
  useEffect(() => {
    const element = ref.current;
    if (!enabled || !element || typeof ResizeObserver === 'undefined') {
      setGeometry(null);
      return;
    }
    // Unsupported engines keep the CSS blur. A parsed URL alone is not a support test;
    // this path is enabled only for the Electron/Chromium Windows renderer.
    if (!CSS.supports('backdrop-filter', `url("#${id}")`)) return;
    let revision = 0, timer = 0, lastWidth = 0, lastHeight = 0;
    const measure = () => {
      const width = element.offsetWidth, height = element.offsetHeight;
      if (width === lastWidth && height === lastHeight) return;
      const initial = !lastWidth;
      lastWidth = width;
      lastHeight = height;
      const current = ++revision;
      window.clearTimeout(timer);
      setGeometry(null);
      if (width < radius * 2 || height < radius * 2) return;
      const padding = Math.ceil(optics.frost * 3);
      const key = material === 'regular' && width < height ? 'volume' : material;
      const apply = (map: Promise<string>) => {
        void map.then(value => {
          if (current === revision) setGeometry({ width, height, padding, map: value });
        }).catch(() => {
          // Decode/canvas failures retain the CSS blur and all controls.
          if (lenses.get(key)?.map === map) lenses.delete(key);
        });
      };
      const cached = lenses.get(key);
      if (cached?.width === width && cached.height === height) return apply(cached.map);
      const create = () => {
        const map = lensMap(width, height, radius, padding);
        lenses.set(key, { width, height, map });
        apply(map);
      };
      // Use a single compositor blur during continuous resizing.
      if (initial) create();
      else timer = window.setTimeout(create, 120);
    };
    const observer = new ResizeObserver(measure);
    observer.observe(element, { box: 'border-box' });
    measure();
    return () => { ++revision; observer.disconnect(); window.clearTimeout(timer); };
  }, [ref, enabled, material, optics, radius, id]);

  const active = enabled && geometry;
  const region = active ? {
    x: -geometry.padding, y: -geometry.padding,
    width: geometry.width + geometry.padding * 2, height: geometry.height + geometry.padding * 2,
  } : null;
  return {
    style: (active ? { '--liquid-glass-filter': `url("#${id}")` } : {}) as CSSProperties,
    filter: active && region ? (
      <svg className="liquid-glass-definitions" aria-hidden="true" focusable="false" width="0" height="0">
        <defs>
          <filter id={id} filterUnits="userSpaceOnUse" primitiveUnits="userSpaceOnUse" {...region} colorInterpolationFilters="sRGB">
            <feColorMatrix in="SourceGraphic" type="saturate" values={String(optics.saturation)} result="backdrop" />
            <feGaussianBlur in="backdrop" stdDeviation={optics.frost} result="frost" />
            <feGaussianBlur in="backdrop" stdDeviation={optics.rim} result="clear" />
            <feImage href={geometry.map} {...region} preserveAspectRatio="none" result="lens" />
            <feDisplacementMap in="frost" in2="lens" scale={optics.depth * 2} xChannelSelector="R" yChannelSelector="G" result="body" />
            <feDisplacementMap in="clear" in2="lens" scale={optics.depth * 2} xChannelSelector="R" yChannelSelector="G" result="edge" />
            {/* The map's blue channel becomes the mask that reveals the clear rim. */}
            <feColorMatrix in="lens" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 1 0 0" result="rim" />
            <feComposite in="edge" in2="rim" operator="in" result="bend" />
            <feMerge><feMergeNode in="body" /><feMergeNode in="bend" /></feMerge>
          </filter>
        </defs>
      </svg>
    ) : null,
  };
}

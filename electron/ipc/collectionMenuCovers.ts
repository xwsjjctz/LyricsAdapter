import { nativeImage, type Menu, type NativeImage } from 'electron';
import type { NativeCollectionMenuItem } from '../../src/types/nativeContextMenu';
import { loadArtwork, loadDefaultArtwork } from '../services/artwork';
import { createCoverQueue } from './coverQueue';

// 16 logical pixels in a native menu, with a 2x representation for Retina/HiDPI.
const SIZE = 32;
const RADIUS = 6; // 3 logical pixels, matching the web menu's 5px on a 26px cover.
const RETRY_AFTER_MS = 30_000;

function menuIcon(data: Buffer | null): NativeImage | undefined {
  if (!data) return undefined;
  const icon = nativeImage.createFromBuffer(data, { scaleFactor: 2 });
  if (icon.isEmpty()) return undefined;
  const pixels = icon.toBitmap({ scaleFactor: 2 });
  if (pixels.length !== SIZE * SIZE * 4) return icon;

  // Native menus draw the bitmap directly. Antialias the four corners and
  // scale all premultiplied channels together, regardless of RGBA/BGRA order.
  for (let y = 0; y < SIZE; y++) {
    const dy = RADIUS - Math.min(y, SIZE - 1 - y) - 0.5;
    if (dy <= 0) continue;
    for (let x = 0; x < SIZE; x++) {
      const dx = RADIUS - Math.min(x, SIZE - 1 - x) - 0.5;
      if (dx <= 0) continue;
      const coverage = Math.max(0, RADIUS + 0.5 - Math.hypot(dx, dy));
      if (coverage >= 1) continue;
      const offset = (y * SIZE + x) * 4;
      for (let i = offset; i < offset + 4; i++) pixels[i] = Math.round(pixels[i]! * coverage);
    }
  }
  return nativeImage.createFromBitmap(pixels, { width: SIZE, height: SIZE, scaleFactor: 2 });
}

/** Keep only the current dropdown's small icons. Fetches use the same bounded
 * queue and disk cache as the other native surfaces, never blocking popup. */
export function createCollectionMenuCovers() {
  const icons = new Map<string, NativeImage>();
  const listeners = new Set<(url: string, icon: NativeImage) => void>();
  let wanted = new Set<string>();
  let retryAfter = 0;
  let fallback: NativeImage | undefined;
  const queue = createCoverQueue(url => loadArtwork(url, SIZE), (url, data) => {
    const icon = menuIcon(data);
    if (!icon) return;
    icons.set(url, icon);
    for (const apply of listeners) apply(url, icon);
  }, 'CollectionMenu');

  function prepare(urls: string[]) {
    const next = new Set(urls);
    const unchanged = next.size === wanted.size && urls.every(url => wanted.has(url));
    if (unchanged && (icons.size === wanted.size || Date.now() < retryAfter)) return;
    // A temporary failure should not leave the default image until restart.
    retryAfter = Date.now() + RETRY_AFTER_MS;
    wanted = next;
    queue.reset();
    for (const url of icons.keys()) if (!wanted.has(url)) icons.delete(url);
    queue.request(urls.filter(url => !icons.has(url)));
  }

  function iconFor(url: string | undefined) {
    const icon = url ? icons.get(url) : undefined;
    if (icon) return icon;
    fallback ??= menuIcon(loadDefaultArtwork(SIZE));
    return fallback;
  }

  function follow(menu: Menu, items: NativeCollectionMenuItem[]) {
    const apply = (url: string, icon: NativeImage) => {
      for (const item of items) {
        if (item.cover !== url) continue;
        const entry = menu.getMenuItemById(item.id);
        if (entry) entry.icon = icon;
      }
    };
    listeners.add(apply);
    return () => listeners.delete(apply);
  }

  return { prepare, iconFor, follow };
}

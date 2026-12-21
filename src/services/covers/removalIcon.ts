import type { Track } from '../../types';
import { DEFAULT_COVER_ARTWORK_URL, realCoverUrl, toCoverThumb } from './coverUrl';

/** Prefer different albums, but keep the stack for a selection from one album. */
export function selectRemovalCovers(tracks: readonly Track[], selectedIds: ReadonlySet<string>): (string | undefined)[] {
  const distinct = new Set<string>();
  const repeats: string[] = [];
  const count = Math.min(3, selectedIds.size);
  for (const track of tracks) {
    if (!selectedIds.has(track.id)) continue;
    const url = realCoverUrl(track.coverUrl);
    if (!url) continue;
    if (distinct.has(url) && repeats.length < count) repeats.push(url);
    distinct.add(url);
    if (distinct.size === count) break;
  }
  const covers: (string | undefined)[] = [...distinct, ...repeats].slice(0, count);
  while (covers.length < count) covers.push(undefined);
  return covers;
}

// A slow CDN must not hold up the confirmation. Load all layers concurrently.
function thumbnail(url: string): Promise<HTMLImageElement | null> {
  return new Promise(resolve => {
    const image = new Image();
    image.crossOrigin = 'anonymous';
    const timer = setTimeout(() => {
      image.removeAttribute('src');
      resolve(null);
    }, 250);
    image.onload = () => { clearTimeout(timer); resolve(image); };
    image.onerror = () => { clearTimeout(timer); resolve(null); };
    image.src = url;
  });
}

function drawCover(ctx: CanvasRenderingContext2D, image: HTMLImageElement, x: number, y: number, size: number) {
  const crop = Math.min(image.naturalWidth, image.naturalHeight);
  ctx.beginPath();
  ctx.roundRect(x, y, size, size, size * 0.15);
  ctx.save();
  ctx.shadowColor = 'rgba(0,0,0,0.45)';
  ctx.shadowBlur = 4;
  ctx.shadowOffsetY = 2;
  ctx.fillStyle = '#29292c';
  ctx.fill();
  ctx.restore();
  ctx.save();
  ctx.clip();
  ctx.drawImage(image, (image.naturalWidth - crop) / 2, (image.naturalHeight - crop) / 2, crop, crop, x, y, size, size);
  ctx.strokeStyle = 'rgba(255,255,255,0.5)';
  ctx.stroke();
  ctx.restore();
}

/** Small, outlined caution triangle that remains legible over light and dark artwork. */
function drawWarning(ctx: CanvasRenderingContext2D) {
  const gold = ctx.createLinearGradient(0, 38, 0, 61);
  gold.addColorStop(0, '#ffe54c');
  gold.addColorStop(1, '#e7a000');
  ctx.beginPath();
  ctx.moveTo(48, 40);
  ctx.quadraticCurveTo(50, 36.5, 52, 40);
  ctx.lineTo(62, 57.5);
  ctx.quadraticCurveTo(64, 61, 60, 61);
  ctx.lineTo(40, 61);
  ctx.quadraticCurveTo(36, 61, 38, 57.5);
  ctx.closePath();
  ctx.save();
  ctx.shadowColor = 'rgba(0,0,0,0.65)';
  ctx.shadowBlur = 4;
  ctx.shadowOffsetY = 2;
  ctx.fillStyle = gold;
  ctx.fill();
  ctx.restore();
  ctx.strokeStyle = '#fff';
  ctx.lineWidth = 1.5;
  ctx.stroke();
  ctx.fillStyle = '#fff';
  ctx.beginPath();
  ctx.roundRect(48.5, 44, 3, 9, 1.5);
  ctx.roundRect(48.4, 54.9, 3.2, 3.2, 1.6);
  ctx.fill();
}

/** One transparent 64pt @2x image for Electron's single native dialog icon slot. */
export async function buildRemovalIcon(covers: readonly (string | undefined)[]): Promise<string | undefined> {
  const urls = covers.slice(0, 3).map(url => toCoverThumb(realCoverUrl(url), 128) || DEFAULT_COVER_ARTWORK_URL);
  const images = new Map<string, HTMLImageElement | null>();
  await Promise.all([...new Set([...urls, DEFAULT_COVER_ARTWORK_URL])].map(async url => {
    images.set(url, await thumbnail(url));
  }));
  const layers = urls.map(url => images.get(url) ?? images.get(DEFAULT_COVER_ARTWORK_URL))
    .filter((image): image is HTMLImageElement => !!image);
  if (!layers.length) return undefined;

  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 128;
  const ctx = canvas.getContext('2d');
  if (!ctx) return undefined;
  ctx.scale(2, 2);
  const step = layers.length === 2 ? 9 : 6;
  const offset = (layers.length - 1) * step;
  for (let i = layers.length - 1; i >= 0; i--) {
    drawCover(ctx, layers[i]!, 2 + i * step, 2 + offset - i * step, 56 - offset);
  }
  drawWarning(ctx);
  return canvas.toDataURL('image/png');
}

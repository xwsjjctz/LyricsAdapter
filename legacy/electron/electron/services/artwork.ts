import fs from 'node:fs';
import path from 'node:path';
import { app, nativeImage, net } from 'electron';
import { REMOTE_COVER_CACHE_DIR, RemoteCoverCache } from './remoteCoverCache';

// Artwork for native surfaces (control bar, command palette, playlist switcher,
// FocusMode glass), decoded in the main process because AppKit draws it.

// app: is the renderer bundle (e.g. the default cover), served by our own handler.
const ALLOWED_ARTWORK_PROTOCOLS = new Set(['cover:', 'https:', 'http:', 'data:', 'app:']);
const MAX_ARTWORK_BYTES = 8 * 1024 * 1024;
const DEFAULT_ARTWORK_FILE = 'default-cover.jpg';
const BUNDLED_ARTWORK_FILES = new Set([DEFAULT_ARTWORK_FILE, 'source-123pan.png', 'source-gdrive.png']);
const bundledArtworkCache = new Map<string, Buffer>();
// nativeImage decodes only PNG and JPEG. Cover CDNs such as y.gtimg.cn
// negotiate WebP from the renderer's <img> Accept header, and Chromium's HTTP
// cache is not keyed on Accept, so a cached renderer response would hand the
// main process undecodable WebP. Skip the cache and ask for decodable formats.
const ARTWORK_REQUEST: RequestInit = {
  cache: 'no-store',
  headers: { Accept: 'image/png,image/jpeg;q=0.9,*/*;q=0.1' },
};

const REMOTE_ARTWORK_PROTOCOLS = new Set(['https:', 'http:']);

async function fetchArtwork(source: string): Promise<Buffer | null> {
  const response = await net.fetch(source, ARTWORK_REQUEST);
  if (!response.ok) return null;
  const declaredSize = Number(response.headers.get('content-length') ?? 0);
  if (declaredSize > MAX_ARTWORK_BYTES) throw new Error('Artwork is too large');
  const data = Buffer.from(await response.arrayBuffer());
  if (data.byteLength > MAX_ARTWORK_BYTES) throw new Error('Artwork is too large');
  return data;
}

let remoteCovers: RemoteCoverCache | null = null;
/** Online covers kept on disk, so surfaces opened after a restart need no network. */
export function remoteCoverCache(): RemoteCoverCache {
  remoteCovers ??= new RemoteCoverCache(path.join(app.getPath('userData'), REMOTE_COVER_CACHE_DIR), async source => {
    const data = await fetchArtwork(source);
    // Only decodable covers are kept; an error page is fetched again next time.
    return data && !nativeImage.createFromBuffer(data).isEmpty() ? data : null;
  });
  return remoteCovers;
}

function resolveBundledArtworkCandidates(fileName: string): string[] {
  if (app.isPackaged && process.resourcesPath) {
    return [path.join(process.resourcesPath, 'dist', fileName)];
  }
  const candidates: string[] = [];
  if (process.env['DIST']) {
    candidates.push(path.join(process.env['DIST'], fileName));
  }
  const appPath = typeof app.getAppPath === 'function' ? app.getAppPath() : process.cwd();
  candidates.push(
    path.join(appPath, 'dist', fileName),
    path.join(appPath, 'assets', 'player', fileName),
  );
  return candidates;
}

export function isBundledArtworkFile(fileName: string): boolean {
  return BUNDLED_ARTWORK_FILES.has(fileName);
}

/** Loads a bundled static artwork image directly from disk, cached per file and size. */
export function loadBundledArtwork(fileName: string, size = 96): Buffer | null {
  const key = `${fileName}:${size}`;
  const cached = bundledArtworkCache.get(key);
  if (cached) return cached;
  for (const candidate of resolveBundledArtworkCandidates(fileName)) {
    try {
      if (!fs.existsSync(candidate)) continue;
      const raw = fs.readFileSync(candidate);
      const image = nativeImage.createFromBuffer(raw);
      if (image.isEmpty()) continue;
      const png = image.resize({ width: size, height: size, quality: 'best' }).toPNG();
      if (png.length > 0) {
        bundledArtworkCache.set(key, png);
        return png;
      }
    } catch {
      // Try next candidate path.
    }
  }
  return null;
}

/** Loads the bundled app-icon cover directly from disk, cached per target size. */
export function loadDefaultArtwork(size = 96): Buffer | null {
  return loadBundledArtwork(DEFAULT_ARTWORK_FILE, size);
}

/** Fetches and decodes an artwork URL into a compact square PNG; null when unavailable. */
export async function loadArtwork(source: string, size = 96): Promise<Buffer | null> {
  const url = new URL(source);
  if (!ALLOWED_ARTWORK_PROTOCOLS.has(url.protocol)) throw new Error('Unsupported artwork protocol');
  const bundledFile = url.protocol === 'app:' ? url.pathname.replace(/^\/+/, '') : '';
  const isBundledAsset = BUNDLED_ARTWORK_FILES.has(bundledFile);
  // Local covers are already files (cover:// keeps its own thumbnails); online ones are cached here.
  let data: Buffer | null;
  try {
    data = REMOTE_ARTWORK_PROTOCOLS.has(url.protocol) ? await remoteCoverCache().get(source) : await fetchArtwork(source);
  } catch (error) {
    if (isBundledAsset) return loadBundledArtwork(bundledFile, size);
    throw error;
  }
  if (!data) return isBundledAsset ? loadBundledArtwork(bundledFile, size) : null;
  const image = nativeImage.createFromBuffer(data);
  if (image.isEmpty()) return isBundledAsset ? loadBundledArtwork(bundledFile, size) : null;
  const resized = image.resize({ width: size, height: size, quality: 'best' });
  return resized.toPNG();
}

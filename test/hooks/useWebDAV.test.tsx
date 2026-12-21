import { act, renderHook } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { WebDAVFile } from '@/services/webdav/webdavClient';

const mocks = vi.hoisted(() => ({
  files: [] as WebDAVFile[],
  snapshot: null as Record<string, { size: number; lastModified: string }> | null,
  cache: new Map<string, Record<string, unknown>>(),
  useMetadataFolder: false,
  manifest: null as {
    version: number;
    generatedAt: string;
    chunkSize: number;
    entries: Record<string, {
      title: string;
      artist: string;
      album: string;
      duration: number;
      fileSize: number;
      fileName: string;
      lastModified: string;
      chunkId: number;
      hasCover: boolean;
      hasLyrics: boolean;
      hasSyncedLyrics: boolean;
      embeddedWordLyricsScanned?: boolean;
    }>;
  } | null,
  readMetadata: vi.fn(),
  upload: vi.fn(async () => undefined),
  setFileListSnapshot: vi.fn(async () => undefined),
  saveMetadataCache: vi.fn(async (_cache: Map<string, Record<string, unknown>>) => undefined),
}));

vi.mock('@/services/webdav/webdavClient', () => ({
  webdavClient: {
    hasConfig: () => true,
    getConfig: () => ({ serverUrl: 'https://dav.example.com', username: 'u', password: 'p' }),
    listFiles: async () => mocks.files,
    clearCdnCache: vi.fn(),
  },
}));
vi.mock('@/services/storage/indexedDBStorage', () => ({
  indexedDBStorage: {
    getFileListSnapshot: async () => mocks.snapshot,
    setFileListSnapshot: mocks.setFileListSnapshot,
  },
}));
vi.mock('@/services/webdav/providerConfig', () => ({
  getEffectiveConfig: () => ({
    batchSize: () => 2,
    useMetadataFolder: () => mocks.useMetadataFolder,
    allowWrite: () => true,
  }),
}));
vi.mock('@/services/webdav/metadataCache', () => ({
  loadMetadataCache: async () => new Map(mocks.cache),
  saveMetadataCache: mocks.saveMetadataCache,
  migrateCachedCover: async (meta: unknown) => meta,
}));
vi.mock('@/services/webdav/metadataReader', () => ({
  createMetadataReader: () => ({ readMetadata: mocks.readMetadata, readCover: vi.fn() }),
}));
vi.mock('@/services/webdav/manifestSync', () => ({ createManifestSync: () => ({ upload: mocks.upload }) }));
vi.mock('@/services/webdav/metadataFolderService', () => ({
  metadataFolderService: { loadManifest: async () => mocks.manifest, clearCache: vi.fn() },
}));
vi.mock('@/services/webdav/chunkDetails', () => ({
  populateDetailsFromChunks: vi.fn(async () => undefined),
}));
vi.mock('@/services/webdav/coverStore', () => ({ storeCoverLocally: async (url: string) => url }));

import { useWebDAV } from '@/hooks/useWebDAV';
import type { Track } from '@/types';

const file = (name: string, size = 10): WebDAVFile => ({ name, path: `/${name}`, size, lastModified: 'd', isDirectory: false });
const parsed = (title: string) => ({ title, artist: 'A', album: 'L', duration: 5, fileSize: 10, lastModified: 'd' });

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>(res => { resolve = res; });
  return { promise, resolve };
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.cache.clear();
  mocks.snapshot = null;
  mocks.useMetadataFolder = false;
  mocks.manifest = null;
  mocks.readMetadata.mockImplementation(async (f: WebDAVFile) => parsed(f.name));
});

async function load() {
  const { result } = renderHook(() => useWebDAV());
  let outcome: Awaited<ReturnType<typeof result.current.loadWebDAVFiles>> | undefined;
  await act(async () => { outcome = await result.current.loadWebDAVFiles(); });
  return { result, outcome: outcome! };
}

describe('useWebDAV loading', () => {
  it('parses every file on a cold start and records the listing after the manifest is written', async () => {
    mocks.files = [file('a.flac'), file('b.flac'), file('c.flac')];
    const { outcome, result } = await load();

    expect(outcome.type).toBe('full');
    expect(outcome.type === 'full' && outcome.tracks.map(t => t.title)).toEqual(['a.flac', 'b.flac', 'c.flac']);
    expect(mocks.readMetadata).toHaveBeenCalledTimes(3);
    expect(mocks.upload).toHaveBeenCalledBefore(mocks.setFileListSnapshot);
    expect(mocks.setFileListSnapshot).toHaveBeenCalledWith({ '/a.flac': { size: 10, lastModified: 'd' }, '/b.flac': { size: 10, lastModified: 'd' }, '/c.flac': { size: 10, lastModified: 'd' } });
    expect(result.current.loadProgress).toBeNull();
  });

  it('builds the list from cache without reading headers when listing, snapshot and cache agree', async () => {
    mocks.files = [file('a.flac')];
    mocks.snapshot = { '/a.flac': { size: 10, lastModified: 'd' } };
    mocks.cache.set('/a.flac', parsed('Cached'));
    const { outcome } = await load();

    expect(outcome.type === 'full' && outcome.tracks[0]?.title).toBe('Cached');
    expect(mocks.readMetadata).not.toHaveBeenCalled();
  });

  it('reads only added files and reports removals as a diff', async () => {
    mocks.files = [file('a.flac'), file('new.flac')];
    mocks.snapshot = { '/a.flac': { size: 10, lastModified: 'd' }, '/gone.flac': { size: 1, lastModified: 'd' } };
    mocks.cache.set('/a.flac', parsed('Cached'));
    const { outcome } = await load();

    expect(outcome).toMatchObject({ type: 'diff', removed: ['webdav-/gone.flac'], updated: [] });
    expect(outcome.type === 'diff' && outcome.added.map(t => t.title)).toEqual(['new.flac']);
    expect(mocks.readMetadata).toHaveBeenCalledTimes(1);
    expect(mocks.saveMetadataCache).toHaveBeenCalled();
  });

  it('keeps the old listing when the manifest upload fails, so the next start re-checks', async () => {
    mocks.files = [file('a.flac')];
    mocks.upload.mockRejectedValueOnce(new Error('offline'));
    const { result } = await load();

    expect(mocks.setFileListSnapshot).not.toHaveBeenCalled();
    expect(result.current.error).toContain('offline');
  });

  it('does not show 0:00 placeholder tracks on cold start and enqueues each track as it finishes parsing', async () => {
    mocks.files = [file('a.flac'), file('b.flac')];
    const dA = deferred<ReturnType<typeof parsed>>();
    const dB = deferred<ReturnType<typeof parsed>>();
    mocks.readMetadata
      .mockImplementationOnce(() => dA.promise)
      .mockImplementationOnce(() => dB.promise);

    const updates: Track[][] = [];
    const { result } = renderHook(() => useWebDAV({ onTracksUpdated: tracks => updates.push(tracks) }));
    let loadPromise!: ReturnType<typeof result.current.loadWebDAVFiles>;
    await act(async () => {
      loadPromise = result.current.loadWebDAVFiles();
      await Promise.resolve();
      await Promise.resolve();
    });

    // While both reads are pending, no 0:00 placeholder rows are exposed.
    expect(result.current.webdavTracks).toEqual([]);
    expect(result.current.loadProgress).toEqual({ loaded: 0, total: 2 });
    expect(updates.at(-1)).toEqual([]);

    // File B finishes first: appears immediately while A is still pending.
    await act(async () => {
      dB.resolve(parsed('Parsed B'));
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(result.current.webdavTracks.map(t => ({ title: t.title, duration: t.duration }))).toEqual([
      { title: 'Parsed B', duration: 5 },
    ]);
    expect(result.current.loadProgress).toEqual({ loaded: 1, total: 2 });
    expect(updates.at(-1)?.map(t => t.title)).toEqual(['Parsed B']);

    // File A finishes next: stable listing order [A, B] is preserved.
    await act(async () => {
      dA.resolve(parsed('Parsed A'));
      await loadPromise;
    });
    expect(result.current.webdavTracks.map(t => t.title)).toEqual(['Parsed A', 'Parsed B']);
    expect(result.current.loadProgress).toBeNull();
  });

  it('keeps the manifest fast path immediate while withholding uncached files until parsed', async () => {
    mocks.useMetadataFolder = true;
    mocks.files = [file('manifest.flac'), file('fresh.flac')];
    mocks.manifest = {
      version: 3,
      generatedAt: '2026-01-01T00:00:00Z',
      chunkSize: 50,
      entries: {
        '/manifest.flac': {
          title: 'From Manifest',
          artist: 'Artist M',
          album: 'Album M',
          duration: 180,
          fileSize: 10,
          fileName: 'manifest.flac',
          lastModified: 'd',
          chunkId: 0,
          hasCover: true,
          hasLyrics: false,
          hasSyncedLyrics: false,
          embeddedWordLyricsScanned: true,
        },
      },
    };
    const dFresh = deferred<ReturnType<typeof parsed>>();
    mocks.readMetadata.mockImplementationOnce(() => dFresh.promise);

    const { result } = renderHook(() => useWebDAV());
    let loadPromise!: ReturnType<typeof result.current.loadWebDAVFiles>;
    await act(async () => {
      loadPromise = result.current.loadWebDAVFiles();
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });

    // Manifest-backed track is ready immediately; uncached track waits.
    expect(result.current.webdavTracks.map(t => t.title)).toEqual(['From Manifest']);
    expect(result.current.loadProgress).toEqual({ loaded: 1, total: 2 });
    expect(mocks.readMetadata).toHaveBeenCalledTimes(1);

    await act(async () => {
      dFresh.resolve(parsed('Fresh Track'));
      await loadPromise;
    });
    expect(result.current.webdavTracks.map(t => t.title)).toEqual(['From Manifest', 'Fresh Track']);
  });

  it('keeps the local word-lyrics scanned flag when the manifest entry lacks it', async () => {
    mocks.useMetadataFolder = true;
    // .m4a has no embedded word lyrics, so the manifest entry stays valid without the flag.
    mocks.files = [file('manifest.m4a')];
    mocks.cache.set('/manifest.m4a', { ...parsed('Cached'), embeddedWordLyricsScanned: true });
    mocks.manifest = {
      version: 3,
      generatedAt: '2026-01-01T00:00:00Z',
      chunkSize: 50,
      entries: {
        '/manifest.m4a': {
          title: 'From Manifest',
          artist: 'Artist M',
          album: 'Album M',
          duration: 180,
          fileSize: 10,
          fileName: 'manifest.m4a',
          lastModified: 'd',
          chunkId: 0,
          hasCover: true,
          hasLyrics: false,
          hasSyncedLyrics: false,
        },
      },
    };

    await load();

    const saved = mocks.saveMetadataCache.mock.calls.at(-1)?.[0] as Map<string, Record<string, unknown>>;
    expect(saved.get('/manifest.m4a')).toMatchObject({ title: 'From Manifest', embeddedWordLyricsScanned: true });
  });

  it('drops late metadata results after cancelLoad()', async () => {
    mocks.files = [file('slow.flac')];
    const dSlow = deferred<ReturnType<typeof parsed>>();
    mocks.readMetadata.mockImplementationOnce(() => dSlow.promise);

    const { result } = renderHook(() => useWebDAV());
    let loadPromise!: ReturnType<typeof result.current.loadWebDAVFiles>;
    await act(async () => {
      loadPromise = result.current.loadWebDAVFiles();
      await Promise.resolve();
      await Promise.resolve();
    });

    await act(async () => {
      result.current.cancelLoad();
      dSlow.resolve(parsed('Late Song'));
      const outcome = await loadPromise;
      expect(outcome).toEqual({ type: 'error', error: 'WebDAV load cancelled' });
    });
    expect(result.current.webdavTracks).toEqual([]);
  });
});

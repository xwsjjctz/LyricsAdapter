import { act, renderHook } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Chunk, Manifest, ManifestEntry } from '@/services/webdav/metadataFolderService';

const mocks = vi.hoisted(() => ({
  files: [] as { name: string; path: string; size: number; lastModified: string; isDirectory: boolean }[],
  manifest: null as Manifest | null,
  chunks: new Map<string, Chunk>(),
  saves: [] as { chunks: Map<string, Chunk>; manifest: Manifest }[],
  parse: vi.fn(),
  complete: vi.fn(),
  loadWebDAVFiles: vi.fn(),
  commands: new Map<string, () => Promise<void>>(),
}));

vi.mock('@/services/logger', () => ({ logger: { info: vi.fn(), warn: vi.fn(), error: vi.fn(), debug: vi.fn() } }));
vi.mock('@/services/webdav/webdavClient', () => ({
  webdavClient: {
    hasConfig: () => true,
    getConfig: () => ({ serverUrl: 'https://dav.example.com', username: 'u', password: 'p', readonly: false }),
    listFiles: async () => mocks.files,
    fetchFileRange: async () => new ArrayBuffer(64),
    fetchFileRangeDirect: async () => new ArrayBuffer(64),
    uploadMetaJson: vi.fn(async () => undefined),
    clearCdnCache: vi.fn(),
  },
}));
vi.mock('@/hooks/useWebDAV', () => ({
  useWebDAV: () => ({ loadProgress: null, loadWebDAVFiles: mocks.loadWebDAVFiles, clearWebdavCache: vi.fn() }),
}));
vi.mock('@/services/metadata/metadataService', () => ({
  parseMetadataFromBuffer: mocks.parse,
  completeCloudLyricTags: mocks.complete,
  parseCoverFromRange: vi.fn(() => ''),
  supportsEmbeddedWordLyrics: (name: string) => /\.(flac|mp3)$/i.test(name),
}));
vi.mock('@/services/webdav/providerConfig', () => ({
  getEffectiveConfig: () => ({
    allowWrite: () => true,
    useMetadataFolder: () => true,
    useDirectHeaderRead: () => false,
    batchSize: () => 4,
  }),
}));
vi.mock('@/services/webdav/metadataFolderService', async () => {
  const actual = await vi.importActual<typeof import('@/services/webdav/metadataFolderService')>('@/services/webdav/metadataFolderService');
  return {
    ...actual,
    metadataFolderService: {
      loadManifest: async () => mocks.manifest,
      loadChunk: async (chunkId: string) => mocks.chunks.get(chunkId) ?? null,
      saveChunksAndManifest: async (chunks: Map<string, Chunk>, manifest: Manifest) => {
        mocks.saves.push({ chunks, manifest });
        return true;
      },
      clearCache: vi.fn(),
    },
  };
});
vi.mock('@/services/cloud/cloudSourceHealth', () => ({
  cloudSourceHealth: { markConnected: vi.fn(), markUnreachable: vi.fn() },
}));
vi.mock('@/services/debugCommands', () => ({
  registerCommand: (name: string, fn: () => Promise<void>) => {
    mocks.commands.set(name, fn);
    return () => undefined;
  },
}));

import { useLibraryCloudSync } from '@/hooks/useLibraryCloudSync';

const manifestEntry = (overrides: Partial<ManifestEntry> = {}): ManifestEntry => ({
  title: 'Song',
  artist: 'Artist',
  album: 'Album',
  duration: 180,
  fileSize: 100,
  fileName: 'a.mp3',
  lastModified: 'd',
  chunkId: '0001',
  hasCover: true,
  hasLyrics: true,
  hasSyncedLyrics: true,
  ...overrides,
});

/** A legacy manifest entry without the word-lyrics marker plus its cached heavy chunk. */
function seedLegacyEntry() {
  mocks.files = [{ name: 'a.mp3', path: '/a.mp3', size: 100, lastModified: 'd', isDirectory: false }];
  mocks.manifest = { version: 3, generatedAt: '2026-01-01T00:00:00Z', chunkSize: 50, entries: { '/a.mp3': manifestEntry() } };
  mocks.chunks.set('0001', {
    chunkId: '0001',
    entries: { '/a.mp3': { coverUrl: 'data:old', lyrics: '旧歌词', syncedLyrics: [{ time: 1, text: '旧' }] } },
  });
}

async function runMetaUpdate() {
  const handler = mocks.commands.get('webdav_meta_update');
  expect(handler).toBeTypeOf('function');
  await act(async () => {
    await handler!();
  });
}

describe('WebDAV metadata scan', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.commands.clear();
    mocks.saves.length = 0;
    mocks.chunks.clear();
    mocks.manifest = null;
    mocks.files = [];
    mocks.loadWebDAVFiles.mockResolvedValue({ type: 'full', tracks: [] });
    mocks.parse.mockReturnValue({ title: 'Song', artist: 'Artist', album: 'Album', duration: 180 });
    // A complete parse that finds no lyrics at all (file has none).
    mocks.complete.mockImplementation(async (parsed: Record<string, unknown>) => parsed);
  });

  function mount() {
    return renderHook(() => useLibraryCloudSync({
      dataSource: 'local',
      onLoadCloudTracks: vi.fn(),
      onMergeCloudTracks: vi.fn(),
    }));
  }

  it('keeps cached lyrics when a re-scan finds none and marks the file as scanned', async () => {
    seedLegacyEntry();
    mount();
    await runMetaUpdate();

    const save = mocks.saves.at(-1)!;
    expect(save.manifest.entries['/a.mp3']).toMatchObject({
      embeddedWordLyricsScanned: true,
      hasLyrics: true,
      hasSyncedLyrics: true,
    });
    expect(save.chunks.get('0001')?.entries['/a.mp3']).toEqual({
      coverUrl: 'data:old',
      lyrics: '旧歌词',
      syncedLyrics: [{ time: 1, text: '旧' }],
    });
  });

  it('leaves the file unscanned when the lyric range read fails so the next sync retries', async () => {
    seedLegacyEntry();
    mocks.complete.mockImplementationOnce(async (parsed: Record<string, unknown>) => ({ ...parsed, lyricTagScanIncomplete: true }));
    mount();

    await runMetaUpdate();

    const first = mocks.saves.at(-1)!;
    expect(first.manifest.entries['/a.mp3']?.embeddedWordLyricsScanned).toBeUndefined();
    expect(first.chunks.get('0001')?.entries['/a.mp3']).toMatchObject({ lyrics: '旧歌词', syncedLyrics: [{ time: 1, text: '旧' }] });
    expect(mocks.parse).toHaveBeenCalledTimes(1);

    // Next sync sees the marker missing again and re-parses the file.
    mocks.manifest = first.manifest;
    mocks.chunks.clear();
    mocks.chunks.set('0001', first.chunks.get('0001')!);
    await runMetaUpdate();
    expect(mocks.parse).toHaveBeenCalledTimes(2);
  });

  it('writes freshly scanned lyrics and marks the file as scanned', async () => {
    seedLegacyEntry();
    mocks.complete.mockImplementationOnce(async (parsed: Record<string, unknown>) => ({
      ...parsed,
      lyrics: '新歌词',
      syncedLyrics: [{ time: 2, text: '新' }],
    }));
    mount();
    await runMetaUpdate();

    const save = mocks.saves.at(-1)!;
    expect(save.manifest.entries['/a.mp3']).toMatchObject({
      embeddedWordLyricsScanned: true,
      hasLyrics: true,
      hasSyncedLyrics: true,
    });
    expect(save.chunks.get('0001')?.entries['/a.mp3']).toEqual({
      coverUrl: 'data:old',
      lyrics: '新歌词',
      syncedLyrics: [{ time: 2, text: '新' }],
    });
  });
});

import { afterEach, describe, expect, it, vi } from 'vitest';
import { indexedDBStorage } from '@/services/storage/indexedDBStorage';

const { openCursor, put, loadMetadataCache } = vi.hoisted(() => ({
  openCursor: vi.fn(), put: vi.fn(), loadMetadataCache: vi.fn(),
}));
vi.mock('@/services/desktopAdapter', () => ({ getDesktopAPIAsync: async () => ({ loadMetadataCache }) }));
vi.mock('idb', () => ({
  openDB: async () => ({
    transaction: () => ({ store: { openCursor }, done: Promise.resolve() }),
    put, close: vi.fn(),
  }),
}));

describe('metadata cache warm-up', () => {
  afterEach(async () => {
    await indexedDBStorage.close();
    openCursor.mockReset();
    put.mockReset();
    loadMetadataCache.mockReset();
  });

  it('stops after the last valid IDs that fit and restores FIFO order', async () => {
    const pastLimit = vi.fn();
    const older = { key: 'b', value: { title: '  Song B  ' }, continue: pastLimit };
    const invalid = { key: '', value: {}, continue: async () => older };
    openCursor.mockResolvedValue({
      key: 'c', value: { wordLyrics: 'lyrics', wordLyricsFormat: 'qrc' }, continue: async () => invalid,
    });

    const entries = await indexedDBStorage.loadMetadataTail(2);
    expect(openCursor).toHaveBeenCalledWith(null, 'prev');
    expect([...entries.keys()]).toEqual(['b', 'c']);
    expect(entries.get('b')?.title).toBe('Song B');
    expect(entries.get('c')?.wordLyrics).toBe('lyrics');
    expect(pastLimit).not.toHaveBeenCalled();
  });

  it('loads a small cache to the end and skips a zero-capacity read', async () => {
    openCursor.mockResolvedValue({ key: 'a', value: {}, continue: async () => null });
    expect((await indexedDBStorage.loadMetadataTail(0)).size).toBe(0);
    expect([...(await indexedDBStorage.loadMetadataTail(300)).keys()]).toEqual(['a']);
    expect(openCursor).toHaveBeenCalledTimes(1);
  });

  it('migrates the whole desktop fallback without keeping more than 300 entries', async () => {
    const { metadataCacheService } = await import('@/services/storage/metadataCacheService');
    openCursor.mockResolvedValue(null);
    loadMetadataCache.mockResolvedValue({
      entries: Object.fromEntries(Array.from({ length: 301 }, (_, i) => [`id-${i}`, { title: `Song ${i}` }])),
    });

    await metadataCacheService.initialize();
    expect(put).toHaveBeenCalledTimes(301);
    expect(metadataCacheService.has('id-0')).toBe(false);
    expect(metadataCacheService.has('id-1')).toBe(true);
    expect(metadataCacheService.has('id-300')).toBe(true);
  });
});

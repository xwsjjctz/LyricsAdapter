import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '@/types';
import type { GDriveAudioFile, GDriveStatus } from '@/shared/gdrive';
import type { GDriveCachedMetadata, GDriveFileSnapshotEntry } from '@/services/gdrive/types';

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

const mocks = vi.hoisted(() => ({
  status: {
    configured: true,
    hasClientSecret: false,
    clientId: 'cid',
    authorized: true,
    accountEmail: 'user@example.com',
    folderId: 'folder-1',
    folderName: 'Music',
  } as GDriveStatus,
  scanFiles: [] as GDriveAudioFile[],
  snapshot: null as Record<string, GDriveFileSnapshotEntry> | null,
  cachedMetadata: {} as Record<string, GDriveCachedMetadata>,
  readGDriveMetadata: vi.fn(),
  replaceAllGDriveMetadata: vi.fn(async () => undefined),
  setGDriveFileListSnapshot: vi.fn(async () => undefined),
  gdriveCancelScan: vi.fn(async () => undefined),
  coverExists: vi.fn(async () => true),
}));

vi.mock('@/services/desktopAdapter', () => ({
  getDesktopAPI: () => ({
    gdriveGetStatus: async () => mocks.status,
    gdriveScanFolder: async () => ({ files: mocks.scanFiles, truncated: false, foldersScanned: 1 }),
    gdriveCancelScan: mocks.gdriveCancelScan,
    coverExists: mocks.coverExists,
  }),
}));

vi.mock('@/services/storage/indexedDBStorage', () => ({
  indexedDBStorage: {
    initialize: async () => undefined,
    getGDriveFileListSnapshot: async () => mocks.snapshot,
    getAllGDriveMetadata: async () => ({ ...mocks.cachedMetadata }),
    replaceAllGDriveMetadata: mocks.replaceAllGDriveMetadata,
    setGDriveFileListSnapshot: mocks.setGDriveFileListSnapshot,
    clearGDriveMetadata: vi.fn(async () => undefined),
    clearGDriveFileListSnapshot: vi.fn(async () => undefined),
  },
}));

vi.mock('@/services/gdrive/gdriveMetadataReader', () => ({
  readGDriveMetadata: mocks.readGDriveMetadata,
}));

import { GDriveSyncService } from '@/services/gdrive/gdriveSyncService';

const makeFile = (id: string, name: string): GDriveAudioFile => ({
  id,
  name,
  parentId: 'folder-1',
  size: 1000,
  modifiedTime: '2026-01-01T00:00:00Z',
  md5Checksum: `md5-${id}`,
  mimeType: 'audio/flac',
});

const makeMeta = (file: GDriveAudioFile, title: string, duration = 210): GDriveCachedMetadata => ({
  title,
  artist: 'Artist',
  album: 'Album',
  duration,
  coverUrl: `cover://gdrive-${file.id}`,
  size: file.size,
  modifiedTime: file.modifiedTime,
  md5Checksum: file.md5Checksum,
});

const flushMicrotasks = () => new Promise<void>(resolve => setTimeout(resolve, 0));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.readGDriveMetadata.mockReset();
  mocks.scanFiles = [];
  mocks.snapshot = null;
  mocks.cachedMetadata = {};
});

describe('GDriveSyncService progressive per-track enqueue', () => {
  it('withholds uncached tracks until each track finishes parsing and enqueues in listing order', async () => {
    const f1 = makeFile('1', 'Track One.flac');
    const f2 = makeFile('2', 'Track Two.flac');
    const f3 = makeFile('3', 'Track Three.flac');
    mocks.scanFiles = [f1, f2, f3];

    const d1 = deferred<GDriveCachedMetadata>();
    const d2 = deferred<GDriveCachedMetadata>();
    const d3 = deferred<GDriveCachedMetadata>();
    mocks.readGDriveMetadata
      .mockImplementationOnce(() => d1.promise)
      .mockImplementationOnce(() => d2.promise)
      .mockImplementationOnce(() => d3.promise);

    const service = new GDriveSyncService();
    const applied: Track[][] = [];
    service.setApplier(tracks => applied.push(tracks));

    const syncPromise = service.syncNow();
    await flushMicrotasks();

    // Cold start: no 0:00 placeholders are pushed while parsing is still in flight.
    expect(applied).toEqual([[]]);
    expect(service.getState()).toMatchObject({ status: 'syncing', loaded: 0, total: 3 });

    // File #2 finishes first: immediately enqueued with full metadata and cover.
    d2.resolve(makeMeta(f2, 'Second Parsed', 185));
    await flushMicrotasks();
    expect(applied.at(-1)?.map(t => ({ title: t.title, duration: t.duration, coverUrl: t.coverUrl }))).toEqual([
      { title: 'Second Parsed', duration: 185, coverUrl: 'cover://gdrive-2' },
    ]);
    expect(service.getState()).toMatchObject({ status: 'syncing', loaded: 1, total: 3 });

    // File #1 finishes next: listing order [1, 2] is preserved.
    d1.resolve(makeMeta(f1, 'First Parsed', 200));
    await flushMicrotasks();
    expect(applied.at(-1)?.map(t => t.title)).toEqual(['First Parsed', 'Second Parsed']);
    expect(service.getState()).toMatchObject({ status: 'syncing', loaded: 2, total: 3 });

    // File #3 finishes last: sync completes cleanly.
    d3.resolve(makeMeta(f3, 'Third Parsed', 240));
    const finalState = await syncPromise;
    expect(finalState).toMatchObject({ status: 'done', loaded: 3, total: 3 });
    expect(applied.at(-1)?.map(t => t.title)).toEqual(['First Parsed', 'Second Parsed', 'Third Parsed']);
  });

  it('shows valid cached tracks immediately while withholding newly added uncached tracks', async () => {
    const cachedFile = makeFile('cached', 'Cached.flac');
    const addedFile = makeFile('added', 'Added.flac');
    mocks.scanFiles = [cachedFile, addedFile];
    mocks.snapshot = {
      [cachedFile.id]: {
        size: cachedFile.size,
        modifiedTime: cachedFile.modifiedTime,
        md5Checksum: cachedFile.md5Checksum,
        lrcFileId: '',
      },
    };
    mocks.cachedMetadata = {
      [cachedFile.id]: makeMeta(cachedFile, 'Already Ready', 300),
    };

    const addedDeferred = deferred<GDriveCachedMetadata>();
    mocks.readGDriveMetadata.mockImplementationOnce(() => addedDeferred.promise);

    const service = new GDriveSyncService();
    const applied: Track[][] = [];
    service.setApplier(tracks => applied.push(tracks));

    const syncPromise = service.syncNow();
    await flushMicrotasks();

    // Only the cached track appears initially; the uncached track is withheld.
    expect(applied.at(-1)?.map(t => t.title)).toEqual(['Already Ready']);
    expect(service.getState()).toMatchObject({ status: 'syncing', loaded: 1, total: 2 });

    addedDeferred.resolve(makeMeta(addedFile, 'Newly Parsed', 150));
    await syncPromise;
    expect(applied.at(-1)?.map(t => t.title)).toEqual(['Already Ready', 'Newly Parsed']);
  });

  it('ignores late per-track results after cancelSync()', async () => {
    const f1 = makeFile('1', 'Slow.flac');
    mocks.scanFiles = [f1];
    const d1 = deferred<GDriveCachedMetadata>();
    mocks.readGDriveMetadata.mockImplementationOnce(() => d1.promise);

    const service = new GDriveSyncService();
    const applied: Track[][] = [];
    service.setApplier(tracks => applied.push(tracks));

    const syncPromise = service.syncNow();
    await flushMicrotasks();
    const callsBeforeCancel = applied.length;

    service.cancelSync();
    d1.resolve(makeMeta(f1, 'Late Track', 220));
    await syncPromise;
    await flushMicrotasks();

    expect(applied.length).toBe(callsBeforeCancel);
    expect(service.getState()).toMatchObject({ status: 'idle', loaded: 0, total: 0 });
    expect(mocks.replaceAllGDriveMetadata).not.toHaveBeenCalled();
  });

  it('falls back to filename row only after parse fails or returns empty tags, without caching those entries', async () => {
    const failedFile = makeFile('fail', 'Artist X - Broken.flac');
    const emptyFile = makeFile('empty', 'Artist Y - Untagged.flac');
    mocks.scanFiles = [failedFile, emptyFile];

    const dFail = deferred<GDriveCachedMetadata>();
    const dEmpty = deferred<GDriveCachedMetadata>();
    mocks.readGDriveMetadata
      .mockImplementationOnce(() => dFail.promise)
      .mockImplementationOnce(() => dEmpty.promise);

    const service = new GDriveSyncService();
    const applied: Track[][] = [];
    service.setApplier(tracks => applied.push(tracks));

    const syncPromise = service.syncNow();
    await flushMicrotasks();
    expect(applied).toEqual([[]]);

    dFail.reject(new Error('network timeout'));
    await flushMicrotasks();
    expect(applied.at(-1)?.map(t => ({ title: t.title, duration: t.duration }))).toEqual([
      { title: 'Broken', duration: 0 },
    ]);

    dEmpty.resolve({
      title: '',
      artist: '',
      album: '',
      duration: 0,
      size: emptyFile.size,
      modifiedTime: emptyFile.modifiedTime,
      md5Checksum: emptyFile.md5Checksum,
    });
    await syncPromise;

    expect(applied.at(-1)?.map(t => t.title)).toEqual(['Broken', 'Untagged']);
    expect(mocks.replaceAllGDriveMetadata).toHaveBeenCalledWith({});
  });
});

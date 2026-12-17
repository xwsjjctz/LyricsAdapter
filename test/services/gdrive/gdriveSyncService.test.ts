import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '@/types';
import type {
  GDriveAudioFile,
  GDriveChangesCheckPayload,
  GDriveChangesCheckResult,
  GDriveScanResult,
  GDriveStatus,
} from '@/shared/gdrive';
import type {
  GDriveCachedMetadata,
  GDriveFileSnapshotEntry,
  GDriveSyncCursor,
} from '@/services/gdrive/types';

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
  scanResultExtra: {} as Partial<GDriveScanResult>,
  snapshot: null as Record<string, GDriveFileSnapshotEntry> | null,
  cachedMetadata: {} as Record<string, GDriveCachedMetadata>,
  syncCursor: null as GDriveSyncCursor | null,
  readGDriveMetadata: vi.fn(),
  putGDriveMetadataBatch: vi.fn(async (entries: Record<string, GDriveCachedMetadata>) => {
    Object.assign(mocks.cachedMetadata, entries);
  }),
  replaceAllGDriveMetadata: vi.fn(async (entries: Record<string, GDriveCachedMetadata>) => {
    mocks.cachedMetadata = { ...entries };
  }),
  setGDriveFileListSnapshot: vi.fn(async () => undefined),
  setGDriveSyncCursor: vi.fn(async (cursor: GDriveSyncCursor) => {
    mocks.syncCursor = cursor;
  }),
  clearGDriveSyncCursor: vi.fn(async () => {
    mocks.syncCursor = null;
  }),
  clearGDriveMetadata: vi.fn(async () => {
    mocks.cachedMetadata = {};
  }),
  clearGDriveFileListSnapshot: vi.fn(async () => {
    mocks.snapshot = null;
  }),
  gdriveScanFolder: vi.fn(async (): Promise<GDriveScanResult> => ({
    files: mocks.scanFiles,
    truncated: false,
    foldersScanned: 1,
    startPageToken: 'token-initial',
    visitedFolderIds: ['folder-1'],
    hasShortcuts: false,
    ...mocks.scanResultExtra,
  })),
  gdriveCheckChanges: vi.fn(async (_payload: GDriveChangesCheckPayload): Promise<{ success: boolean; result?: GDriveChangesCheckResult; error?: string }> => ({
    success: true,
    result: { status: 'changed' },
  })),
  gdriveCancelScan: vi.fn(async () => undefined),
  coverExists: vi.fn(async () => true),
}));

vi.mock('@/services/desktopAdapter', () => ({
  getDesktopAPI: () => ({
    gdriveGetStatus: async () => mocks.status,
    gdriveScanFolder: mocks.gdriveScanFolder,
    gdriveCheckChanges: mocks.gdriveCheckChanges,
    gdriveCancelScan: mocks.gdriveCancelScan,
    coverExists: mocks.coverExists,
  }),
}));

vi.mock('@/services/storage/indexedDBStorage', () => ({
  indexedDBStorage: {
    initialize: async () => undefined,
    getGDriveFileListSnapshot: async () => mocks.snapshot,
    getAllGDriveMetadata: async () => ({ ...mocks.cachedMetadata }),
    putGDriveMetadataBatch: mocks.putGDriveMetadataBatch,
    replaceAllGDriveMetadata: mocks.replaceAllGDriveMetadata,
    setGDriveFileListSnapshot: mocks.setGDriveFileListSnapshot,
    clearGDriveMetadata: mocks.clearGDriveMetadata,
    clearGDriveFileListSnapshot: mocks.clearGDriveFileListSnapshot,
    getGDriveSyncCursor: async () => mocks.syncCursor,
    setGDriveSyncCursor: mocks.setGDriveSyncCursor,
    clearGDriveSyncCursor: mocks.clearGDriveSyncCursor,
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
  embeddedWordLyricsScanned: true,
});

const flushMicrotasks = () => new Promise<void>(resolve => setTimeout(resolve, 0));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.readGDriveMetadata.mockReset();
  mocks.status = {
    configured: true,
    hasClientSecret: false,
    clientId: 'cid',
    authorized: true,
    accountEmail: 'user@example.com',
    folderId: 'folder-1',
    folderName: 'Music',
  };
  mocks.scanFiles = [];
  mocks.scanResultExtra = {};
  mocks.snapshot = null;
  mocks.cachedMetadata = {};
  mocks.syncCursor = null;
  mocks.coverExists.mockResolvedValue(true);
  // Re-establish default cache-write behaviour after per-test overrides.
  mocks.putGDriveMetadataBatch.mockImplementation(async (entries: Record<string, GDriveCachedMetadata>) => {
    Object.assign(mocks.cachedMetadata, entries);
  });
  mocks.clearGDriveMetadata.mockImplementation(async () => {
    mocks.cachedMetadata = {};
  });
  mocks.clearGDriveFileListSnapshot.mockImplementation(async () => {
    mocks.snapshot = null;
  });
  mocks.gdriveCheckChanges.mockResolvedValue({
    success: true,
    result: { status: 'changed' },
  });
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

describe('GDriveSyncService sliding concurrency pool & incremental flush', () => {
  it('runs up to 6 concurrent parses and does not block remaining slots behind a slow file', async () => {
    const files = Array.from({ length: 10 }, (_, idx) => makeFile(`f${idx}`, `Track ${idx}.flac`));
    mocks.scanFiles = files;

    const gates = files.map(() => deferred<GDriveCachedMetadata>());
    let inFlight = 0;
    let maxInFlight = 0;
    const startedIds: string[] = [];

    mocks.readGDriveMetadata.mockImplementation(async (file: GDriveAudioFile) => {
      const idx = Number(file.id.slice(1));
      startedIds.push(file.id);
      inFlight += 1;
      maxInFlight = Math.max(maxInFlight, inFlight);
      try {
        return await gates[idx]!.promise;
      } finally {
        inFlight -= 1;
      }
    });

    const service = new GDriveSyncService();
    const syncPromise = service.syncNow();
    await flushMicrotasks();

    // Peak concurrency should be 6 (strictly > 3 and <= 6).
    expect(maxInFlight).toBe(6);
    expect(startedIds).toEqual(['f0', 'f1', 'f2', 'f3', 'f4', 'f5']);

    // Keep f0 slow while resolving f1..f5 -> slots immediately pick up f6..f9.
    for (let i = 1; i <= 5; i++) {
      gates[i]!.resolve(makeMeta(files[i]!, `Title ${i}`));
    }
    await flushMicrotasks();
    expect(startedIds).toEqual(['f0', 'f1', 'f2', 'f3', 'f4', 'f5', 'f6', 'f7', 'f8', 'f9']);
    expect(maxInFlight).toBeLessThanOrEqual(6);

    // Resolve remaining files including slow f0.
    for (let i = 6; i < 10; i++) {
      gates[i]!.resolve(makeMeta(files[i]!, `Title ${i}`));
    }
    gates[0]!.resolve(makeMeta(files[0]!, 'Title 0'));

    const finalState = await syncPromise;
    expect(finalState).toMatchObject({ status: 'done', loaded: 10, total: 10 });
  });

  it('flushes metadata incrementally every 5 parsed tracks and preserves flushed entries after cancelSync()', async () => {
    const files = Array.from({ length: 7 }, (_, idx) => makeFile(`t${idx}`, `Song ${idx}.flac`));
    mocks.scanFiles = files;

    const gates = files.map(() => deferred<GDriveCachedMetadata>());
    mocks.readGDriveMetadata.mockImplementation((file: GDriveAudioFile) => {
      const idx = Number(file.id.slice(1));
      return gates[idx]!.promise;
    });

    const service = new GDriveSyncService();
    const applied: Track[][] = [];
    service.setApplier(tracks => applied.push(tracks));

    const firstRun = service.syncNow();
    await flushMicrotasks();

    // Resolve first 4 -> not flushed yet.
    for (let i = 0; i < 4; i++) {
      gates[i]!.resolve(makeMeta(files[i]!, `Song ${i}`));
    }
    await flushMicrotasks();
    expect(mocks.putGDriveMetadataBatch).not.toHaveBeenCalled();

    // Resolve 5th -> triggers first incremental batch flush of 5 entries.
    gates[4]!.resolve(makeMeta(files[4]!, 'Song 4'));
    await flushMicrotasks();
    expect(mocks.putGDriveMetadataBatch).toHaveBeenCalledTimes(1);
    expect(Object.keys(mocks.cachedMetadata).sort()).toEqual(['t0', 't1', 't2', 't3', 't4']);

    // Cancel mid-sync; late t5 and t6 must NOT flush or pollute state.
    const callsBeforeCancel = applied.length;
    service.cancelSync();
    gates[5]!.resolve(makeMeta(files[5]!, 'Late Song 5'));
    gates[6]!.resolve(makeMeta(files[6]!, 'Late Song 6'));
    await firstRun;
    await flushMicrotasks();

    expect(mocks.putGDriveMetadataBatch).toHaveBeenCalledTimes(1);
    expect(mocks.replaceAllGDriveMetadata).not.toHaveBeenCalled();
    expect(applied.length).toBe(callsBeforeCancel);
    expect(Object.keys(mocks.cachedMetadata).sort()).toEqual(['t0', 't1', 't2', 't3', 't4']);

    // Next sync resumes from the 5 flushed entries and only parses t5 and t6.
    mocks.readGDriveMetadata.mockReset();
    mocks.readGDriveMetadata.mockImplementation(async (file: GDriveAudioFile) => makeMeta(file, `Resumed ${file.id}`));

    const secondRun = await service.syncNow();
    expect(secondRun).toMatchObject({ status: 'done', loaded: 7, total: 7 });
    expect(mocks.readGDriveMetadata).toHaveBeenCalledTimes(2);
    expect(mocks.readGDriveMetadata.mock.calls.map(c => (c[0] as GDriveAudioFile).id)).toEqual(['t5', 't6']);
  });
});

describe('GDriveSyncService changes.list fast-path', () => {
  it('skips scanFolder and range reads when changes.list reports unchanged, and updates pageToken', async () => {
    const f1 = makeFile('f1', 'One.flac');
    const f2 = makeFile('f2', 'Two.flac');
    mocks.cachedMetadata = {
      f1: makeMeta(f1, 'One Title', 180),
      f2: makeMeta(f2, 'Two Title', 200),
    };
    mocks.syncCursor = {
      folderId: 'folder-1',
      accountEmail: 'user@example.com',
      pageToken: 'tok-100',
      visitedFolderIds: ['folder-1', 'sub-1'],
      hasShortcuts: false,
      files: [f1, f2],
    };
    mocks.gdriveCheckChanges.mockResolvedValueOnce({
      success: true,
      result: { status: 'unchanged', newStartPageToken: 'tok-105' },
    });

    const service = new GDriveSyncService();
    const applied: Track[][] = [];
    service.setApplier(tracks => applied.push(tracks));

    const finalState = await service.syncNow();

    expect(finalState).toMatchObject({
      status: 'done',
      loaded: 2,
      total: 2,
      summary: { total: 2, added: 0, removed: 0, updated: 0, parsed: 0 },
    });
    expect(mocks.gdriveCheckChanges).toHaveBeenCalledWith({
      pageToken: 'tok-100',
      knownFolderIds: ['folder-1', 'sub-1'],
      knownFileIds: ['f1', 'f2'],
    });
    expect(mocks.gdriveScanFolder).not.toHaveBeenCalled();
    expect(mocks.readGDriveMetadata).not.toHaveBeenCalled();
    expect(mocks.setGDriveSyncCursor).toHaveBeenCalledWith(expect.objectContaining({
      pageToken: 'tok-105',
    }));
    expect(applied.at(-1)?.map(t => t.title)).toEqual(['One Title', 'Two Title']);
  });

  it('falls back to full scan when changes.list reports changed or rescan-required', async () => {
    const f1 = makeFile('f1', 'One.flac');
    const f2 = makeFile('f2', 'Two.flac');
    mocks.scanFiles = [f1, f2];
    mocks.scanResultExtra = { startPageToken: 'tok-200', visitedFolderIds: ['folder-1'], hasShortcuts: false };
    mocks.cachedMetadata = { f1: makeMeta(f1, 'One Title', 180) };
    mocks.syncCursor = {
      folderId: 'folder-1',
      accountEmail: 'user@example.com',
      pageToken: 'tok-100',
      visitedFolderIds: ['folder-1'],
      hasShortcuts: false,
      files: [f1],
    };
    mocks.gdriveCheckChanges.mockResolvedValueOnce({
      success: true,
      result: { status: 'changed', newStartPageToken: 'tok-150' },
    });
    mocks.readGDriveMetadata.mockResolvedValueOnce(makeMeta(f2, 'Two Title', 200));

    const service = new GDriveSyncService();
    const state = await service.syncNow();

    expect(state.status).toBe('done');
    expect(mocks.gdriveScanFolder).toHaveBeenCalledTimes(1);
    expect(mocks.setGDriveSyncCursor).toHaveBeenCalledWith(expect.objectContaining({
      folderId: 'folder-1',
      pageToken: 'tok-200',
    }));
  });

  it('bypasses fast-path when hasShortcuts is true, local cover is missing, or folderId changed', async () => {
    const f1 = makeFile('f1', 'One.flac');
    mocks.scanFiles = [f1];
    mocks.cachedMetadata = { f1: makeMeta(f1, 'One Title', 180) };
    mocks.readGDriveMetadata.mockResolvedValue(makeMeta(f1, 'One Title', 180));

    const service = new GDriveSyncService();

    // Case 1: hasShortcuts = true
    mocks.syncCursor = {
      folderId: 'folder-1',
      accountEmail: 'user@example.com',
      pageToken: 'tok-100',
      visitedFolderIds: ['folder-1'],
      hasShortcuts: true,
      files: [f1],
    };
    await service.syncNow();
    expect(mocks.gdriveCheckChanges).not.toHaveBeenCalled();
    expect(mocks.gdriveScanFolder).toHaveBeenCalledTimes(1);

    // Case 2: missing local cover
    vi.clearAllMocks();
    mocks.syncCursor = {
      folderId: 'folder-1',
      accountEmail: 'user@example.com',
      pageToken: 'tok-100',
      visitedFolderIds: ['folder-1'],
      hasShortcuts: false,
      files: [f1],
    };
    mocks.coverExists.mockResolvedValueOnce(false);
    await service.syncNow();
    expect(mocks.gdriveCheckChanges).not.toHaveBeenCalled();
    expect(mocks.gdriveScanFolder).toHaveBeenCalledTimes(1);

    // Case 3: switched folderId
    vi.clearAllMocks();
    mocks.coverExists.mockResolvedValue(true);
    mocks.status = { ...mocks.status, folderId: 'folder-2' };
    mocks.syncCursor = {
      folderId: 'folder-1',
      accountEmail: 'user@example.com',
      pageToken: 'tok-100',
      visitedFolderIds: ['folder-1'],
      hasShortcuts: false,
      files: [f1],
    };
    await service.syncNow();
    expect(mocks.gdriveCheckChanges).not.toHaveBeenCalled();
    expect(mocks.gdriveScanFolder).toHaveBeenCalledWith('folder-2');
  });
});

describe('GDriveSyncService clearCache() during a running sync', () => {
  it('cancels the sync, drains the in-flight flush, then clears all three stores', async () => {
    const files = Array.from({ length: 6 }, (_, idx) => makeFile(`c${idx}`, `Cached ${idx}.flac`));
    mocks.scanFiles = files;
    const gates = files.map(() => deferred<GDriveCachedMetadata>());
    mocks.readGDriveMetadata.mockImplementation((file: GDriveAudioFile) => {
      const idx = Number(file.id.slice(1));
      return gates[idx]!.promise;
    });

    const events: string[] = [];
    const flushGate = deferred<void>();
    mocks.putGDriveMetadataBatch.mockImplementation(async (entries: Record<string, GDriveCachedMetadata>) => {
      events.push(`flush:start:${Object.keys(entries).length}`);
      await flushGate.promise;
      Object.assign(mocks.cachedMetadata, entries);
      events.push('flush:end');
    });
    mocks.clearGDriveMetadata.mockImplementation(async () => {
      events.push('clear:metadata');
      mocks.cachedMetadata = {};
    });
    mocks.clearGDriveFileListSnapshot.mockImplementation(async () => {
      events.push('clear:snapshot');
      mocks.snapshot = null;
    });

    const service = new GDriveSyncService();
    const syncPromise = service.syncNow();
    await flushMicrotasks();

    // Five parsed tracks trigger the incremental batch flush, which hangs mid-write.
    for (let i = 0; i < 5; i++) gates[i]!.resolve(makeMeta(files[i]!, `Cached ${i}`));
    await flushMicrotasks();
    expect(events).toEqual(['flush:start:5']);

    const clearPromise = service.clearCache();
    await flushMicrotasks();

    // The run is invalidated and its scan cancelled immediately, but the stores
    // must wait for the IndexedDB write that is already in flight.
    expect(mocks.gdriveCancelScan).toHaveBeenCalledTimes(1);
    expect(events).toEqual(['flush:start:5']);
    expect(mocks.clearGDriveMetadata).not.toHaveBeenCalled();

    flushGate.resolve();
    await clearPromise;

    expect(events).toEqual(['flush:start:5', 'flush:end', 'clear:metadata', 'clear:snapshot']);
    expect(mocks.clearGDriveSyncCursor).toHaveBeenCalledTimes(1);
    expect(mocks.cachedMetadata).toEqual({});

    // A late parse and the run's own write-back must not resurrect the cleared cache.
    gates[5]!.resolve(makeMeta(files[5]!, 'Late Cached 5'));
    await syncPromise;
    await flushMicrotasks();

    expect(mocks.putGDriveMetadataBatch).toHaveBeenCalledTimes(1);
    expect(mocks.replaceAllGDriveMetadata).not.toHaveBeenCalled();
    expect(mocks.setGDriveFileListSnapshot).not.toHaveBeenCalled();
    expect(mocks.setGDriveSyncCursor).not.toHaveBeenCalled();
    expect(mocks.cachedMetadata).toEqual({});
    expect(mocks.snapshot).toBeNull();
    expect(service.getState()).toMatchObject({ status: 'idle' });
  });
});

describe('GDriveSyncService cursor account binding', () => {
  it('rejects the previous account cursor for the same folder and rewrites it for the new account', async () => {
    const f1 = makeFile('f1', 'One.flac');
    mocks.scanFiles = [f1];
    mocks.readGDriveMetadata.mockResolvedValueOnce(makeMeta(f1, 'One Title', 180));
    mocks.status = { ...mocks.status, accountEmail: 'alice@example.com' };

    const service = new GDriveSyncService();
    const firstState = await service.syncNow();

    expect(firstState.status).toBe('done');
    expect(mocks.setGDriveSyncCursor).toHaveBeenCalledWith(expect.objectContaining({
      folderId: 'folder-1',
      accountEmail: 'alice@example.com',
    }));

    // Re-authorize as another account; the shared folder id and its cache stay.
    mocks.status = { ...mocks.status, accountEmail: ' Bob@Example.com ' };
    mocks.readGDriveMetadata.mockReset();
    vi.clearAllMocks();

    const secondState = await service.syncNow();

    expect(secondState.status).toBe('done');
    expect(mocks.gdriveCheckChanges).not.toHaveBeenCalled();
    expect(mocks.gdriveScanFolder).toHaveBeenCalledWith('folder-1');
    expect(mocks.setGDriveSyncCursor).toHaveBeenCalledWith(expect.objectContaining({
      folderId: 'folder-1',
      accountEmail: 'bob@example.com',
    }));
    // The cached rows are reusable, but only through a scan that re-verified membership.
    expect(mocks.readGDriveMetadata).not.toHaveBeenCalled();
  });

  it('rejects a legacy cursor without accountEmail and rescans for the current account', async () => {
    const f1 = makeFile('f1', 'One.flac');
    mocks.scanFiles = [f1];
    mocks.cachedMetadata = { f1: makeMeta(f1, 'One Title', 180) };
    mocks.syncCursor = {
      folderId: 'folder-1',
      pageToken: 'tok-legacy',
      visitedFolderIds: ['folder-1'],
      hasShortcuts: false,
      files: [f1],
    } as unknown as GDriveSyncCursor;

    const service = new GDriveSyncService();
    const state = await service.syncNow();

    expect(state.status).toBe('done');
    expect(mocks.gdriveCheckChanges).not.toHaveBeenCalled();
    expect(mocks.gdriveScanFolder).toHaveBeenCalledTimes(1);
    expect(mocks.setGDriveSyncCursor).toHaveBeenCalledWith(expect.objectContaining({
      accountEmail: 'user@example.com',
      pageToken: 'token-initial',
    }));
  });

  it('clears a cursor of another account when the current account email is unknown', async () => {
    const f1 = makeFile('f1', 'One.flac');
    mocks.scanFiles = [f1];
    mocks.readGDriveMetadata.mockResolvedValueOnce(makeMeta(f1, 'One Title', 180));
    mocks.status = { ...mocks.status, accountEmail: null };
    mocks.syncCursor = {
      folderId: 'folder-1',
      accountEmail: 'alice@example.com',
      pageToken: 'tok-100',
      visitedFolderIds: ['folder-1'],
      hasShortcuts: false,
      files: [f1],
    };

    const service = new GDriveSyncService();
    await service.syncNow();

    expect(mocks.gdriveCheckChanges).not.toHaveBeenCalled();
    expect(mocks.gdriveScanFolder).toHaveBeenCalledTimes(1);
    expect(mocks.setGDriveSyncCursor).not.toHaveBeenCalled();
    expect(mocks.clearGDriveSyncCursor).toHaveBeenCalled();
  });
});

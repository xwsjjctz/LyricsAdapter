import type { Track } from '../../types';
import { getDesktopAPI, type DesktopAPI } from '../desktopAdapter';
import { logger } from '../logger';
import { indexedDBStorage } from '../storage/indexedDBStorage';
import { coverFileIdFromUrl } from '../covers/coverUrl';
import type { GDriveAudioFile, GDriveStatus } from '../../shared/gdrive';
import { readGDriveMetadata } from './gdriveMetadataReader';
import {
  buildGDriveSnapshot,
  diffGDriveFiles,
  enrichGDriveTrack,
  fileToGDriveTrack,
  isGDriveCacheValid,
} from './trackMapping';
import type { GDriveCachedMetadata } from './types';

/**
 * Google Drive library synchronization.
 *
 * Discovery runs in the main process (`ipc:gdrive:scanFolder`); this service
 * diffs the listing against the IndexedDB snapshot, parses only added or
 * changed files over short ranges, and hands the resulting cloud-slot rows to
 * whichever slot writer registered itself from the composition root. It never
 * touches WebDAV rows: the two providers share the cloud slot by source, and
 * each sync only replaces its own members.
 *
 * Every sync is a numbered run. A newer run (or an explicit cancel because the
 * account, folder or credentials changed) aborts the main-process scan, bumps
 * the run counter, and makes the older run drop every late result instead of
 * patching state or the library.
 */

const PARSE_CONCURRENCY = 6;
/** Flush parsed metadata to IndexedDB every N completed tracks for crash/cancel resume. */
const PROGRESS_FLUSH_COUNT = 5;
/** Cover-existence checks are one local stat each; keep them bounded. */
const COVER_CHECK_CONCURRENCY = 6;

export interface GDriveSyncSummary {
  total: number;
  added: number;
  removed: number;
  updated: number;
  parsed: number;
}

export type GDriveSyncStatus = 'idle' | 'syncing' | 'done' | 'error';

/**
 * Why a run failed, for the states the UI can explain itself. `sync-failed`
 * covers everything the service cannot name (network, Drive API, main process)
 * and keeps its raw `message` as the technical detail.
 */
export type GDriveSyncErrorCode =
  | 'not-configured'
  | 'not-authorized'
  | 'no-folder'
  | 'scan-truncated'
  | 'sync-failed';

export interface GDriveSyncState {
  status: GDriveSyncStatus;
  /** Technical detail of the last failure (never translated); empty while idle. */
  message: string;
  /** Known failure the UI localizes itself; null unless `status` is `error`. */
  errorCode: GDriveSyncErrorCode | null;
  loaded: number;
  total: number;
  summary: GDriveSyncSummary | null;
  lastSyncAt: number | null;
}

const INITIAL_STATE: GDriveSyncState = {
  status: 'idle',
  message: '',
  errorCode: null,
  loaded: 0,
  total: 0,
  summary: null,
  lastSyncAt: null,
};

type GDriveSyncListener = (state: GDriveSyncState) => void;
type GDriveTrackApplier = (tracks: Track[]) => void;

/** Thrown inside a run that was superseded so its failure is not reported. */
class SyncSupersededError extends Error {
  constructor() {
    super('Google Drive sync was superseded by a newer request');
    this.name = 'SyncSupersededError';
  }
}

/** A failure the settings panel explains with a localized message. */
class GDriveSyncError extends Error {
  constructor(
    public readonly code: GDriveSyncErrorCode,
    message: string,
  ) {
    super(message);
    this.name = 'GDriveSyncError';
  }
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function errorCode(error: unknown): GDriveSyncErrorCode {
  return error instanceof GDriveSyncError ? error.code : 'sync-failed';
}

/** Account emails are compared case- and whitespace-insensitively; empty means unknown. */
function normalizeAccountEmail(email: string | null | undefined): string {
  return (email ?? '').trim().toLowerCase();
}

function truncatedScanMessage(foldersScanned: number): string {
  return `Google Drive scan stopped after ${foldersScanned} folders (folder limit reached); `
    + 'the library was left unchanged. Narrow the music folder or split it into smaller ones.';
}

export class GDriveSyncService {
  private state: GDriveSyncState = INITIAL_STATE;
  private readonly listeners = new Set<GDriveSyncListener>();
  private applier: GDriveTrackApplier | null = null;
  /** Id of the newest run; every older run is stale and must not patch anything. */
  private runCounter = 0;
  private activeRun: { id: number; promise: Promise<GDriveSyncState> } | null = null;
  /**
   * Serializes every IndexedDB cache write of this service. Each queued write
   * re-checks that its run is still current when it starts, so `clearCache()`
   * can drain the chain and nothing that ran before the wipe writes after it.
   */
  private pendingFlush: Promise<void> = Promise.resolve();

  getState(): GDriveSyncState {
    return this.state;
  }

  subscribe(listener: GDriveSyncListener): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  /** The composition root registers the cloud-slot writer; null unregisters it. */
  setApplier(applier: GDriveTrackApplier | null): void {
    this.applier = applier;
  }

  private patch(patch: Partial<GDriveSyncState>): void {
    this.state = { ...this.state, ...patch };
    for (const listener of this.listeners) listener(this.state);
  }

  /** Applies a patch only while `runId` is still the newest run. */
  private patchRun(runId: number, patch: Partial<GDriveSyncState>): void {
    if (runId !== this.runCounter) return;
    this.patch(patch);
  }

  private assertCurrentRun(runId: number): void {
    if (runId !== this.runCounter) throw new SyncSupersededError();
  }

  /**
   * Queues a cache write behind every earlier write and skips it entirely when
   * `runId` was superseded (cancelled or replaced) before it started. A flush
   * already in flight is never interrupted; `clearCache()` awaits the chain.
   * A failing write still reaches the caller, while the chain itself stays
   * usable so a later `clearCache()` cannot be blocked by an earlier error.
   */
  private enqueueCacheWrite(runId: number, task: () => Promise<void>): Promise<void> {
    const queued = this.pendingFlush.then(async () => {
      if (runId !== this.runCounter) return;
      await task();
    });
    this.pendingFlush = queued.catch(() => {});
    return queued;
  }

  /** Wipes all three Drive caches; callers order it relative to running writes. */
  private async clearAllCaches(): Promise<void> {
    await indexedDBStorage.clearGDriveMetadata();
    await indexedDBStorage.clearGDriveFileListSnapshot();
    await indexedDBStorage.clearGDriveSyncCursor();
  }

  /** Renderer status of the stored Drive configuration; null in browser mode. */
  async getStatus(): Promise<GDriveStatus | null> {
    const api = getDesktopAPI();
    if (!api) return null;
    try {
      return await api.gdriveGetStatus();
    } catch (error) {
      logger.warn('[GDriveSync] Status lookup failed:', error);
      return null;
    }
  }

  /** Syncs only when a folder is selected and the account is authorized. */
  async syncIfConfigured(): Promise<GDriveSyncState | null> {
    const status = await this.getStatus();
    if (!status?.configured || !status.authorized || !status.folderId) return null;
    return this.syncNow();
  }

  /**
   * Starts a sync, superseding any run already in flight: the old scan is
   * aborted and its results are dropped. Concurrent manual triggers therefore
   * cannot interleave two listings into the cloud slot.
   */
  syncNow(): Promise<GDriveSyncState> {
    this.cancelSync();
    const id = ++this.runCounter;
    const promise = this.run(id).finally(() => {
      if (this.activeRun?.id === id) this.activeRun = null;
    });
    this.activeRun = { id, promise };
    return promise;
  }

  /**
   * Invalidates the running sync and stops the main-process folder scan.
   * Used when the OAuth client, music folder or account changes, and by
   * "supersede" inside `syncNow()`.
   */
  cancelSync(): void {
    const hadRun = this.activeRun !== null || this.state.status === 'syncing';
    this.runCounter += 1;
    this.activeRun = null;
    if (hadRun) {
      const api = getDesktopAPI();
      if (api?.gdriveCancelScan) {
        void api.gdriveCancelScan().catch(error => {
          logger.debug('[GDriveSync] Cancelling the Drive scan failed:', error);
        });
      }
    }
    if (this.state.status === 'syncing') {
      this.patch({ status: 'idle', message: '', errorCode: null, loaded: 0, total: 0 });
    }
  }

  /**
   * Forgets a failed run once its cause was addressed (a folder was selected,
   * the account was signed out), so the panel does not keep an outdated error.
   */
  clearError(): void {
    if (this.state.status !== 'error') return;
    this.patch({ status: 'idle', message: '', errorCode: null, loaded: 0, total: 0 });
  }

  /**
   * Forgets every cached Drive entry; the next sync reparses from scratch.
   *
   * The running sync is cancelled first, so its late parses and its final
   * snapshot/cursor writes are dropped, and any incremental flush already sent
   * to IndexedDB is drained before the stores are cleared. Otherwise that flush
   * or the run's own full write-back would resurrect the cache just cleared.
   */
  async clearCache(): Promise<void> {
    this.cancelSync();
    await this.pendingFlush.catch(() => {});
    await this.clearAllCaches();
  }

  private async run(id: number): Promise<GDriveSyncState> {
    const api = getDesktopAPI();
    if (!api) {
      this.patchRun(id, {
        status: 'error',
        message: 'Google Drive is available in the desktop app only',
        errorCode: 'sync-failed',
      });
      return this.state;
    }

    this.patchRun(id, { status: 'syncing', message: '', errorCode: null, loaded: 0, total: 0 });

    try {
      const status = await this.requireAuthorized(api);
      this.assertCurrentRun(id);
      const folderId = status.folderId!;
      const accountEmail = normalizeAccountEmail(status.accountEmail);

      const fastTracks = await this.tryChangesFastPath(id, api, folderId, accountEmail);
      if (fastTracks !== null) {
        this.assertCurrentRun(id);
        this.applier?.(fastTracks);
        const fastSummary: GDriveSyncSummary = {
          total: fastTracks.length,
          added: 0,
          removed: 0,
          updated: 0,
          parsed: 0,
        };
        this.patchRun(id, {
          status: 'done',
          message: '',
          errorCode: null,
          loaded: fastTracks.length,
          total: fastTracks.length,
          summary: fastSummary,
          lastSyncAt: Date.now(),
        });
        logger.info(`[GDriveSync] Fast-path unchanged (${fastTracks.length} files, skipped scan & range reads)`);
        return this.state;
      }

      const scan = await api.gdriveScanFolder(folderId);
      this.assertCurrentRun(id);

      if (scan.truncated) {
        // A partial listing is not a membership baseline: applying it would
        // delete every track that lives in a folder the walk never reached.
        logger.warn(
          `[GDriveSync] Scan was truncated after ${scan.foldersScanned} folders; keeping the current library`,
        );
        this.patchRun(id, {
          status: 'error',
          message: truncatedScanMessage(scan.foldersScanned),
          errorCode: 'scan-truncated',
          loaded: 0,
          total: 0,
        });
        return this.state;
      }

      const files = scan.files;
      if (files.length === 0) {
        this.assertCurrentRun(id);
        // Uses the internal clear instead of `clearCache()`, which would cancel
        // this very run: the write is queued behind earlier flushes and checked.
        await this.enqueueCacheWrite(id, () => this.clearAllCaches());
        this.assertCurrentRun(id);
        this.applier?.([]);
        this.patchRun(id, {
          status: 'done',
          message: '',
          errorCode: null,
          loaded: 0,
          total: 0,
          summary: { total: 0, added: 0, removed: 0, updated: 0, parsed: 0 },
          lastSyncAt: Date.now(),
        });
        return this.state;
      }

      this.patchRun(id, { total: files.length });
      const tracks = await this.buildTracks(id, files, next => {
        if (id === this.runCounter) this.applier?.(next);
      });
      this.assertCurrentRun(id);

      // A cursor is only useful when it names the account that produced it.
      const canResumeFromCursor = Boolean(
        scan.startPageToken
        && scan.visitedFolderIds
        && scan.visitedFolderIds.length > 0
        && accountEmail.length > 0,
      );
      await this.enqueueCacheWrite(id, () => (canResumeFromCursor
        ? indexedDBStorage.setGDriveSyncCursor({
          folderId,
          accountEmail,
          pageToken: scan.startPageToken!,
          visitedFolderIds: scan.visitedFolderIds!,
          hasShortcuts: Boolean(scan.hasShortcuts),
          files,
        })
        : indexedDBStorage.clearGDriveSyncCursor()));
      this.assertCurrentRun(id);

      this.applier?.(tracks);

      const summary = this.state.summary;
      this.patchRun(id, { status: 'done', message: '', errorCode: null, loaded: files.length, lastSyncAt: Date.now(), summary });
      logger.info(
        '[GDriveSync] Synced'
        + ` ${files.length} files (added=${summary?.added ?? 0} removed=${summary?.removed ?? 0}`
        + ` updated=${summary?.updated ?? 0} parsed=${summary?.parsed ?? 0})`,
      );
      return this.state;
    } catch (error) {
      // A superseded run reports nothing: the newer run owns the visible state.
      if (error instanceof SyncSupersededError || id !== this.runCounter) return this.state;
      const message = errorMessage(error);
      logger.warn('[GDriveSync] Sync failed:', message);
      this.patchRun(id, { status: 'error', message, errorCode: errorCode(error) });
      return this.state;
    }
  }

  /**
   * Attempts the O(1) Drive Changes API fast-path when a valid cursor, complete
   * metadata cache, and intact local covers are all present for `folderId`.
   * Returns the ready tracks when unchanged, or `null` to fall back to a full scan.
   */
  private async tryChangesFastPath(
    runId: number,
    api: DesktopAPI,
    folderId: string,
    accountEmail: string,
  ): Promise<Track[] | null> {
    if (!api.gdriveCheckChanges) return null;

    await indexedDBStorage.initialize();
    this.assertCurrentRun(runId);

    const [cursor, cachedMetadata] = await Promise.all([
      indexedDBStorage.getGDriveSyncCursor(),
      indexedDBStorage.getAllGDriveMetadata(),
    ]);
    this.assertCurrentRun(runId);

    // Re-authorizing a different account can leave the same shared folder id and
    // its cache behind. Without a matching account the cursor proves nothing about
    // what the current account can see, so the run falls back to a full scan and
    // rewrites the cursor for this account.
    if (!cursor || accountEmail.length === 0 || cursor.accountEmail !== accountEmail) return null;

    if (
      cursor.folderId !== folderId
      || !cursor.pageToken
      || cursor.hasShortcuts
      || cursor.files.length === 0
      || cursor.visitedFolderIds.length === 0
    ) {
      return null;
    }

    for (const file of cursor.files) {
      if (!isGDriveCacheValid(cachedMetadata[file.id], file)) {
        return null;
      }
    }

    const healCandidates = cursor.files.flatMap(file => {
      const coverId = coverFileIdFromUrl(cachedMetadata[file.id]?.coverUrl);
      return coverId ? [{ fileId: file.id, coverId }] : [];
    });
    if (healCandidates.length > 0) {
      const missingCoverFileIds = await this.findMissingCoverFiles(runId, healCandidates);
      if (missingCoverFileIds.size > 0) {
        logger.info(`[GDriveSync] ${missingCoverFileIds.size} cached cover file(s) missing; bypassing changes fast-path`);
        return null;
      }
    }

    const knownFileIds = [
      ...cursor.files.map(file => file.id),
      ...cursor.files.flatMap(file => (file.lrcFileId ? [file.lrcFileId] : [])),
    ];

    let checkRes: Awaited<ReturnType<DesktopAPI['gdriveCheckChanges']>>;
    try {
      checkRes = await api.gdriveCheckChanges({
        pageToken: cursor.pageToken,
        knownFolderIds: cursor.visitedFolderIds,
        knownFileIds,
      });
    } catch (error) {
      logger.warn('[GDriveSync] changes.list fast-path threw; falling back to full scan:', errorMessage(error));
      return null;
    }
    this.assertCurrentRun(runId);

    if (!checkRes.success || checkRes.result?.status !== 'unchanged') {
      return null;
    }

    const nextPageToken = checkRes.result.newStartPageToken;
    if (nextPageToken && nextPageToken !== cursor.pageToken) {
      await this.enqueueCacheWrite(runId, () => indexedDBStorage.setGDriveSyncCursor({
        ...cursor,
        pageToken: nextPageToken,
      }));
      this.assertCurrentRun(runId);
    }

    return cursor.files.map(file => enrichGDriveTrack(fileToGDriveTrack(file), cachedMetadata[file.id]!));
  }

  /** Reads the stored configuration and fails clearly when it cannot sync yet. */
  private async requireAuthorized(api: DesktopAPI): Promise<GDriveStatus> {
    const status = await api.gdriveGetStatus();
    if (!status.configured) throw new GDriveSyncError('not-configured', 'Google Drive OAuth client ID is not configured');
    if (!status.authorized) throw new GDriveSyncError('not-authorized', 'Google Drive account is not connected');
    if (!status.folderId) throw new GDriveSyncError('no-folder', 'No Google Drive music folder is selected');
    return status;
  }

  /**
   * Diffs the listing against the cached snapshot and metadata, parses only
   * what changed, and returns cloud-slot rows in listing order. Unchanged
   * files never touch the network: their cached tags, cover and duration are
   * reused immediately. Uncached files are withheld until their metadata and
   * cover finish parsing, then enqueued one by one in listing order.
   *
   * A superseded run stops before writing caches, so an old listing can never
   * become the new snapshot.
   */
  private async buildTracks(
    runId: number,
    files: readonly GDriveAudioFile[],
    applyProgress: (tracks: Track[]) => void,
  ): Promise<Track[]> {
    await indexedDBStorage.initialize();
    this.assertCurrentRun(runId);
    const [snapshot, cachedMetadata] = await Promise.all([
      indexedDBStorage.getGDriveFileListSnapshot(),
      indexedDBStorage.getAllGDriveMetadata(),
    ]);
    this.assertCurrentRun(runId);

    const diff = diffGDriveFiles(files, snapshot);
    logger.info(
      '[GDriveSync] Diff: added=' + diff.added.length
      + ' changed=' + diff.changed.length
      + ' unchanged=' + diff.unchanged.length
      + ' removed=' + diff.removedIds.length,
    );

    const tracksById = new Map<string, Track>();
    const metadata: Record<string, GDriveCachedMetadata> = {};

    // A cached cover whose file vanished (an older startup cleanup could treat a
    // live cover as an orphan) must be rebuilt from the audio header: unchanged
    // tracks otherwise keep a dead `cover://` URL after every restart.
    const healCandidates = files.flatMap(file => {
      const cached = cachedMetadata[file.id];
      if (!isGDriveCacheValid(cached, file)) return [];
      const coverId = coverFileIdFromUrl(cached?.coverUrl);
      return coverId ? [{ fileId: file.id, coverId }] : [];
    });
    const missingCoverFileIds = healCandidates.length > 0
      ? await this.findMissingCoverFiles(runId, healCandidates)
      : new Set<string>();
    if (missingCoverFileIds.size > 0) {
      logger.info(`[GDriveSync] ${missingCoverFileIds.size} cached cover file(s) missing; re-reading their metadata`);
    }

    const toParse: GDriveAudioFile[] = [];
    let loaded = 0;

    // Seed only files whose cached metadata and cover are already complete
    // (including entries incrementally flushed before a cancelled earlier run).
    // Uncached files wait until their own parse finishes instead of filling the list with 0:00 placeholders.
    for (const file of files) {
      const cached = cachedMetadata[file.id];
      if (!missingCoverFileIds.has(file.id) && isGDriveCacheValid(cached, file)) {
        metadata[file.id] = cached!;
        tracksById.set(file.id, enrichGDriveTrack(fileToGDriveTrack(file), cached!));
        loaded++;
      } else {
        toParse.push(file);
      }
    }
    this.patchRun(runId, { loaded });
    const orderedTracks = (): Track[] => files
      .map(file => tracksById.get(file.id))
      .filter((track): track is Track => track !== undefined);
    applyProgress(orderedTracks());

    let parsed = 0;
    let nextIndex = 0;
    let pendingFlushBatch: Record<string, GDriveCachedMetadata> = {};
    let pendingFlushCount = 0;

    const enqueueIncrementalFlush = (): void => {
      if (pendingFlushCount === 0) return;
      const batch = pendingFlushBatch;
      pendingFlushBatch = {};
      pendingFlushCount = 0;
      void this.enqueueCacheWrite(runId, async () => {
        try {
          await indexedDBStorage.putGDriveMetadataBatch(batch);
        } catch (error) {
          logger.warn('[GDriveSync] Incremental metadata flush failed:', errorMessage(error));
        }
      });
    };

    const workerCount = Math.min(PARSE_CONCURRENCY, toParse.length);
    const workers = Array.from({ length: workerCount }, async () => {
      while (nextIndex < toParse.length) {
        if (runId !== this.runCounter) return;
        const file = toParse[nextIndex++];
        if (!file) continue;

        const previous = cachedMetadata[file.id];
        let track = fileToGDriveTrack(file);
        if (previous && isGDriveCacheValid(previous, file, false) && !missingCoverFileIds.has(file.id)) {
          track = enrichGDriveTrack(track, previous);
          // Retain the legacy entry if the lyric refresh fails. Its missing scan
          // marker keeps it eligible for another attempt on the next sync.
          metadata[file.id] = previous;
        }
        try {
          const meta = await readGDriveMetadata(file);
          if (runId !== this.runCounter) return;
          parsed++;
          // A file whose tags could not be read falls back to its name-derived row
          // only after the parse attempt ends, and is not cached so the next sync retries it.
          if (meta.title || meta.duration > 0) {
            metadata[file.id] = meta;
            pendingFlushBatch[file.id] = meta;
            pendingFlushCount += 1;
            if (pendingFlushCount >= PROGRESS_FLUSH_COUNT) {
              enqueueIncrementalFlush();
            }
            track = enrichGDriveTrack(fileToGDriveTrack(file), meta);
          }
        } catch (error) {
          if (runId !== this.runCounter) return;
          logger.warn('[GDriveSync] Metadata parse failed for', file.name, '-', errorMessage(error));
        }

        if (runId !== this.runCounter) return;
        tracksById.set(file.id, track);
        loaded++;
        this.patchRun(runId, { loaded: Math.min(loaded, files.length) });
        applyProgress(orderedTracks());
      }
    });
    await Promise.all(workers);
    await this.pendingFlush;

    // The final write-back is queued and re-checked like an incremental flush, so
    // a `clearCache()` that lands while it waits leaves the stores empty.
    this.assertCurrentRun(runId);
    await this.enqueueCacheWrite(runId, async () => {
      await indexedDBStorage.replaceAllGDriveMetadata(metadata);
      await indexedDBStorage.setGDriveFileListSnapshot(buildGDriveSnapshot(files));
    });
    this.assertCurrentRun(runId);
    this.patchRun(runId, {
      summary: {
        total: files.length,
        added: diff.added.length,
        removed: diff.removedIds.length,
        updated: diff.changed.length,
        parsed,
      },
    });

    return orderedTracks();
  }

  /**
   * Cached cover ids whose file is gone from disk. Each check is one local stat
   * in the main process; an IPC failure is treated as "present" so a hiccup
   * cannot trigger a full re-parse storm.
   */
  private async findMissingCoverFiles(
    runId: number,
    entries: readonly { fileId: string; coverId: string }[],
  ): Promise<Set<string>> {
    const api = getDesktopAPI();
    const missing = new Set<string>();
    if (!api?.coverExists) return missing;

    for (let index = 0; index < entries.length; index += COVER_CHECK_CONCURRENCY) {
      this.assertCurrentRun(runId);
      const batch = entries.slice(index, index + COVER_CHECK_CONCURRENCY);
      const results = await Promise.all(batch.map(async entry => ({
        fileId: entry.fileId,
        exists: await api.coverExists(entry.coverId).catch(() => true),
      })));
      for (const result of results) {
        if (!result.exists) missing.add(result.fileId);
      }
    }
    return missing;
  }
}

export const gdriveSyncService = new GDriveSyncService();

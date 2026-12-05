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

const PARSE_CONCURRENCY = 3;
/** Minimum gap between progressive cloud-slot updates during a long parse. */
const PROGRESS_APPLY_INTERVAL_MS = 750;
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

  /** Forgets every cached Drive entry; the next sync reparses from scratch. */
  async clearCache(): Promise<void> {
    await indexedDBStorage.clearGDriveMetadata();
    await indexedDBStorage.clearGDriveFileListSnapshot();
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
      const scan = await api.gdriveScanFolder(status.folderId ?? undefined);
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
        await this.clearCache();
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
   * reused as-is. `applyProgress` receives the rows built so far (throttled)
   * so the library can list immediately and fill covers in as they parse.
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
    // A file needs a network read when its fingerprint changed, and also when
    // its cached tags went missing (e.g. after clearing only the metadata store).
    const needsParse = new Set<string>([
      ...diff.added.map(file => file.id),
      ...diff.changed.map(file => file.id),
    ]);

    // A cached cover whose file vanished (an older startup cleanup could treat a
    // live cover as an orphan) must be rebuilt from the audio header: unchanged
    // tracks otherwise keep a dead `cover://` URL after every restart.
    const healCandidates = files.flatMap(file => {
      if (needsParse.has(file.id)) return [];
      const coverId = coverFileIdFromUrl(cachedMetadata[file.id]?.coverUrl);
      return coverId ? [{ fileId: file.id, coverId }] : [];
    });
    if (healCandidates.length > 0) {
      const missingCoverFileIds = await this.findMissingCoverFiles(runId, healCandidates);
      for (const fileId of missingCoverFileIds) needsParse.add(fileId);
      if (missingCoverFileIds.size > 0) {
        logger.info(`[GDriveSync] ${missingCoverFileIds.size} cached cover file(s) missing; re-reading their metadata`);
      }
    }

    const toParse: GDriveAudioFile[] = [];
    let loaded = 0;

    // Seed every row now: cached files carry their tags already, new ones show
    // their name-derived title until the first range read completes.
    for (const file of files) {
      const cached = cachedMetadata[file.id];
      if (!needsParse.has(file.id) && isGDriveCacheValid(cached, file)) {
        metadata[file.id] = cached!;
        tracksById.set(file.id, enrichGDriveTrack(fileToGDriveTrack(file), cached!));
        loaded++;
      } else {
        toParse.push(file);
        tracksById.set(file.id, fileToGDriveTrack(file));
      }
    }
    this.patchRun(runId, { loaded });
    const orderedTracks = (): Track[] => files
      .map(file => tracksById.get(file.id))
      .filter((track): track is Track => track !== undefined);
    applyProgress(orderedTracks());

    let parsed = 0;
    let lastProgressAt = Date.now();
    for (let index = 0; index < toParse.length; index += PARSE_CONCURRENCY) {
      this.assertCurrentRun(runId);
      const batch = toParse.slice(index, index + PARSE_CONCURRENCY);
      const results = await Promise.allSettled(batch.map(async file => ({
        file,
        meta: await readGDriveMetadata(file),
      })));
      this.assertCurrentRun(runId);

      for (const [batchIndex, result] of results.entries()) {
        const file = batch[batchIndex];
        if (!file) continue;
        if (result.status !== 'fulfilled') {
          logger.warn('[GDriveSync] Metadata parse failed for', file.name, '-', errorMessage(result.reason));
          continue;
        }
        const { meta } = result.value;
        parsed++;
        // A file whose tags could not be read keeps its name-derived row, and
        // its fingerprint is not cached so the next sync retries it.
        if (meta.title || meta.duration > 0) {
          metadata[file.id] = meta;
        }
        tracksById.set(file.id, enrichGDriveTrack(fileToGDriveTrack(file), meta));
      }

      loaded += batch.length;
      this.patchRun(runId, { loaded: Math.min(loaded, files.length) });
      // Covers should appear as they parse, but not one store commit per file.
      if (Date.now() - lastProgressAt >= PROGRESS_APPLY_INTERVAL_MS) {
        lastProgressAt = Date.now();
        applyProgress(orderedTracks());
      }
    }

    this.assertCurrentRun(runId);
    await indexedDBStorage.replaceAllGDriveMetadata(metadata);
    await indexedDBStorage.setGDriveFileListSnapshot(buildGDriveSnapshot(files));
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

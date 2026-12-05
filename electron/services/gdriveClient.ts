import { logger } from '../logger';
import { readArrayBufferWithLimit, readTextWithLimit, validateHttpRangeResponse } from '../utils/httpRange';
import { gdriveAuth } from './gdriveAuth';
import {
  isGDriveAudioFileName,
  isValidGDriveFileId,
  type GDriveAudioFile,
  type GDriveChangesCheckPayload,
  type GDriveChangesCheckResult,
  type GDriveFolderItem,
  type GDriveScanResult,
} from '../../src/shared/gdrive';

const DRIVE_API_BASE = 'https://www.googleapis.com/drive/v3/files';
const DRIVE_CHANGES_API_BASE = 'https://www.googleapis.com/drive/v3/changes';
const FOLDER_MIME_TYPE = 'application/vnd.google-apps.folder';
/** My Drive shows a shared folder as a shortcut; its target holds the real tree. */
const SHORTCUT_MIME_TYPE = 'application/vnd.google-apps.shortcut';
const PAGE_SIZE = 1000;
const MAX_SCAN_FOLDERS = 500;
/** Upper bound for one folder listing; a repeated or endless page token aborts it. */
const MAX_PAGES_PER_LIST = 100;
/** Cap on `changes.list` pages before falling back to a full folder scan. */
const MAX_CHANGE_PAGES = 5;
const MAX_TEXT_FILE_BYTES = 2 * 1024 * 1024; // 2 MB cap for sidecar .lrc
const API_REQUEST_TIMEOUT_MS = 30_000;
const RETRYABLE_STATUSES = new Set([429, 500, 502, 503]);
/** Google API 403 reasons that mean "too many requests", not "not allowed". */
const RATE_LIMIT_403_REASONS = new Set([
  'rateLimitExceeded',
  'userRateLimitExceeded',
  'sharingRateLimitExceeded',
]);
const MAX_TRANSIENT_RETRIES = 4;

interface DriveFileResource {
  id?: string;
  name?: string;
  mimeType?: string;
  size?: string;
  modifiedTime?: string;
  md5Checksum?: string;
  parents?: string[];
  shortcutDetails?: {
    targetId?: string;
    targetMimeType?: string;
  };
}

interface DriveListResponse {
  nextPageToken?: string;
  files?: DriveFileResource[];
}

interface DriveChangeResource {
  fileId?: string;
  removed?: boolean;
  file?: {
    id?: string;
    parents?: string[];
    trashed?: boolean;
    mimeType?: string;
  };
}

interface DriveChangesListResponse {
  nextPageToken?: string;
  newStartPageToken?: string;
  changes?: DriveChangeResource[];
}

class DriveApiHttpError extends Error {
  constructor(
    public readonly status: number,
    message: string,
  ) {
    super(message);
    this.name = 'DriveApiHttpError';
  }
}

export interface MediaStreamRequestOptions {
  method?: string | undefined;
  range?: string | null | undefined;
  signal?: AbortSignal | undefined;
}

/**
 * File discovery strategy boundary.
 *
 * The current implementation uses `drive.readonly` recursive folder scanning.
 * Keeping discovery separate from authenticated Range/media transport allows
 * adding a `drive.file` Picker-based strategy later without touching playback
 * or auth primitives.
 */
export interface GDriveDiscoveryStrategy {
  readonly mode: 'drive.readonly' | 'drive.file';
  listFolders(parentId?: string, signal?: AbortSignal): Promise<GDriveFolderItem[]>;
  scanAudioFiles(folderId: string, signal?: AbortSignal): Promise<GDriveScanResult>;
}

function assertValidFileId(fileId: string, label = 'fileId'): string {
  const trimmed = fileId.trim();
  if (!isValidGDriveFileId(trimmed)) {
    throw new Error(`Invalid Google Drive ${label}`);
  }
  return trimmed;
}

function isAbortError(error: unknown): boolean {
  return error instanceof Error && error.name === 'AbortError';
}

function sleepWithAbort(ms: number, signal?: AbortSignal): Promise<void> {
  if (signal?.aborted) {
    return Promise.reject(new DOMException('The operation was aborted.', 'AbortError'));
  }
  return new Promise((resolve, reject) => {
    const onAbort = () => {
      clearTimeout(timer);
      reject(new DOMException('The operation was aborted.', 'AbortError'));
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', onAbort);
      resolve();
    }, ms);
    signal?.addEventListener('abort', onAbort, { once: true });
  });
}

function computeRetryDelayMs(attempt: number, retryAfterHeader: string | null): number {
  if (retryAfterHeader) {
    const seconds = Number.parseInt(retryAfterHeader, 10);
    if (Number.isFinite(seconds) && seconds > 0) {
      return Math.min(seconds * 1000, 30_000);
    }
  }
  const base = 500 * Math.pow(2, attempt);
  const jitter = Math.floor(Math.random() * 250);
  return Math.min(base + jitter, 15_000);
}

function combineSignals(primary?: AbortSignal, timeoutMs?: number): AbortSignal | undefined {
  const timeoutSignal = timeoutMs && timeoutMs > 0 ? AbortSignal.timeout(timeoutMs) : undefined;
  if (primary && timeoutSignal) {
    return AbortSignal.any([primary, timeoutSignal]);
  }
  return primary ?? timeoutSignal;
}

function stripExtensionLower(fileName: string): string {
  const lastDot = fileName.lastIndexOf('.');
  return (lastDot > 0 ? fileName.slice(0, lastDot) : fileName).toLowerCase();
}

/**
 * Reads the machine reason out of a Drive JSON error body. Google reports the
 * classic shape through `error.errors[].reason` and the newer one through
 * `error.status`; a quota 403 carries a rate-limit reason, a permission 403
 * does not.
 */
async function readDriveErrorReason(response: Response): Promise<string | null> {
  try {
    const payload = await response.json() as {
      error?: { status?: unknown; errors?: Array<{ reason?: unknown }> | undefined } | undefined;
    };
    const errors = payload?.error?.errors;
    if (Array.isArray(errors)) {
      for (const entry of errors) {
        if (typeof entry?.reason === 'string' && entry.reason) return entry.reason;
      }
    }
    const status = payload?.error?.status;
    return typeof status === 'string' && status ? status : null;
  } catch {
    // Non-JSON or truncated error body: treat it as an unclassified failure.
    return null;
  }
}

/**
 * Returns the next page token or aborts the listing. A token the server has
 * already handed out once would loop forever, and an unbounded number of pages
 * would hang the scan; both are treated as hard failures instead.
 */
function nextPageTokenGuarded(
  data: DriveListResponse,
  usedPageTokens: Set<string>,
  pagesFetched: number,
  context: string,
): string | undefined {
  const next = data.nextPageToken;
  if (!next) return undefined;
  if (usedPageTokens.has(next)) {
    throw new Error(`Google Drive ${context} listing repeated a page token; the scan was aborted`);
  }
  if (pagesFetched >= MAX_PAGES_PER_LIST) {
    throw new Error(`Google Drive ${context} listing exceeded ${MAX_PAGES_PER_LIST} pages; the scan was aborted`);
  }
  return next;
}

/**
 * Resolves one listing entry to a browsable folder, or null when the entry is
 * not a folder.
 *
 * Google Drive returns a *shortcut* in `My Drive` when a folder from another
 * drive is added there; `'<shortcutId>' in parents` then lists nothing at all.
 * Folder shortcuts are therefore resolved to `shortcutDetails.targetId`, which
 * is what browsing and recursive scanning must use. Shortcuts to files are not
 * folders and are skipped (an owning folder lists the audio itself).
 */
function resolveFolderEntry(item: DriveFileResource): GDriveFolderItem | null {
  if (typeof item.name !== 'string' || !item.name) return null;

  if (item.mimeType === FOLDER_MIME_TYPE) {
    return typeof item.id === 'string' && isValidGDriveFileId(item.id)
      ? { id: item.id, name: item.name }
      : null;
  }

  if (item.mimeType !== SHORTCUT_MIME_TYPE) return null;
  const details = item.shortcutDetails;
  if (!details || details.targetMimeType !== FOLDER_MIME_TYPE) return null;
  const targetId = typeof details.targetId === 'string' ? details.targetId : '';
  return isValidGDriveFileId(targetId) ? { id: targetId, name: item.name } : null;
}

/**
 * Returns the target folder id when `folderId` is itself a folder shortcut, or
 * null when it is not a shortcut. A shortcut that does not point at a folder is
 * a configuration error rather than an empty folder.
 */
async function resolveFolderShortcutTarget(folderId: string, signal?: AbortSignal): Promise<string | null> {
  const safeId = assertValidFileId(folderId, 'folderId');
  const url = new URL(`${DRIVE_API_BASE}/${encodeURIComponent(safeId)}`);
  url.searchParams.set('fields', 'id, name, mimeType, shortcutDetails(targetId, targetMimeType)');
  url.searchParams.set('supportsAllDrives', 'true');
  const resource = await fetchDriveJsonWithRetry<DriveFileResource>(url.toString(), signal);
  if (resource.mimeType !== SHORTCUT_MIME_TYPE) return null;

  const details = resource.shortcutDetails;
  const targetId = typeof details?.targetId === 'string' ? details.targetId : '';
  if (details?.targetMimeType !== FOLDER_MIME_TYPE || !isValidGDriveFileId(targetId)) {
    throw new Error('The selected Google Drive folder is a shortcut that does not point to a folder');
  }
  return targetId;
}

/**
 * Follows one shortcut hop when the configured music root is itself a folder
 * shortcut (e.g. a root saved before browsing resolved shortcuts). Scanning a
 * shortcut id would return nothing and look like an empty library.
 */
async function resolveMusicRootFolder(folderId: string, signal?: AbortSignal): Promise<string> {
  const safeId = assertValidFileId(folderId, 'folderId');
  const targetId = await resolveFolderShortcutTarget(safeId, signal);
  if (!targetId) return safeId;
  logger.info('[GDriveClient] Music folder is a shortcut; scanning its target folder');
  return targetId;
}

// ---- Layer A: Authenticated Transport, Range & Media Stream ----------------

/**
 * Executes an authenticated fetch to Google Drive. On HTTP 401, triggers the
 * single-flight token refresh lock and retries the request once.
 */
async function fetchDriveAuthorized(
  url: string,
  options: {
    method?: string | undefined;
    headers?: Record<string, string> | undefined;
    signal?: AbortSignal | undefined;
    timeoutMs?: number | undefined;
  } = {},
): Promise<Response> {
  const executeWithToken = async (token: string): Promise<Response> => {
    const headers: Record<string, string> = {
      ...(options.headers ?? {}),
      Authorization: `Bearer ${token}`,
    };
    const signal = combineSignals(options.signal, options.timeoutMs);
    return fetch(url, {
      method: options.method ?? 'GET',
      headers,
      ...(signal ? { signal } : {}),
    });
  };

  let token = await gdriveAuth.getValidAccessToken();
  let response = await executeWithToken(token);

  if (response.status === 401) {
    // Drain/cancel the 401 body before retrying so sockets do not leak.
    await response.body?.cancel().catch(() => {});
    token = await gdriveAuth.getValidAccessToken({ forceRefresh: true, failedToken: token });
    response = await executeWithToken(token);
  }

  return response;
}

/**
 * Authenticated Drive API JSON fetch with exponential backoff on 429/500/502/503
 * and on quota-style 403s (`rateLimitExceeded` / `userRateLimitExceeded` /
 * `sharingRateLimitExceeded`). Permission 403s fail immediately.
 */
async function fetchDriveJsonWithRetry<T>(url: string, signal?: AbortSignal): Promise<T> {
  let lastStatus = 0;

  for (let attempt = 0; attempt <= MAX_TRANSIENT_RETRIES; attempt++) {
    if (signal?.aborted) {
      throw new DOMException('The operation was aborted.', 'AbortError');
    }

    const response = await fetchDriveAuthorized(url, {
      method: 'GET',
      headers: { Accept: 'application/json' },
      signal,
      timeoutMs: API_REQUEST_TIMEOUT_MS,
    });

    if (response.ok) {
      return await response.json() as T;
    }

    lastStatus = response.status;

    // Google reports request-rate limits as 403 with a machine-readable reason.
    // Only those are retried; `insufficientFilePermissions` and friends are final.
    if (response.status === 403) {
      const retryAfter = response.headers.get('retry-after');
      const reason = await readDriveErrorReason(response);
      if (reason && RATE_LIMIT_403_REASONS.has(reason) && attempt < MAX_TRANSIENT_RETRIES) {
        const delayMs = computeRetryDelayMs(attempt, retryAfter);
        logger.warn(`[GDriveClient] Rate-limited (${reason}), retrying in ${delayMs}ms (attempt ${attempt + 1}/${MAX_TRANSIENT_RETRIES})`);
        await sleepWithAbort(delayMs, signal);
        continue;
      }
      throw new Error(`Google Drive API request was denied${reason ? ` (${reason})` : ''}`);
    }

    if (RETRYABLE_STATUSES.has(response.status) && attempt < MAX_TRANSIENT_RETRIES) {
      const retryAfter = response.headers.get('retry-after');
      await response.body?.cancel().catch(() => {});
      const delayMs = computeRetryDelayMs(attempt, retryAfter);
      logger.warn(`[GDriveClient] Transient API status ${response.status}, retrying in ${delayMs}ms (attempt ${attempt + 1}/${MAX_TRANSIENT_RETRIES})`);
      await sleepWithAbort(delayMs, signal);
      continue;
    }

    await response.body?.cancel().catch(() => {});
    throw new DriveApiHttpError(response.status, `Google Drive API request failed: HTTP ${response.status}`);
  }

  throw new Error(`Google Drive API request failed after retries: HTTP ${lastStatus}`);
}

export async function fetchDriveMediaStream(
  fileId: string,
  options: MediaStreamRequestOptions = {},
): Promise<Response> {
  const safeId = assertValidFileId(fileId);
  const url = `${DRIVE_API_BASE}/${encodeURIComponent(safeId)}?alt=media&supportsAllDrives=true`;
  const headers: Record<string, string> = {};
  if (options.range) {
    headers['Range'] = options.range;
  }

  return fetchDriveAuthorized(url, {
    method: options.method ?? 'GET',
    headers,
    signal: options.signal,
  });
}

export async function getDriveFileRange(
  fileId: string,
  start: number,
  end: number,
  signal?: AbortSignal,
): Promise<ArrayBuffer> {
  const safeId = assertValidFileId(fileId);
  if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || end < start) {
    throw new Error(`Invalid byte range: ${start}-${end}`);
  }

  const url = `${DRIVE_API_BASE}/${encodeURIComponent(safeId)}?alt=media&supportsAllDrives=true`;
  const response = await fetchDriveAuthorized(url, {
    method: 'GET',
    headers: { Range: `bytes=${start}-${end}` },
    signal,
    timeoutMs: API_REQUEST_TIMEOUT_MS,
  });

  const validation = validateHttpRangeResponse(
    response.status,
    response.headers.get('content-range'),
    response.headers.get('content-length'),
    start,
    end,
  );
  if (!validation.success) {
    await response.body?.cancel().catch(() => {});
    throw new Error(validation.error ?? 'Invalid Google Drive range response');
  }

  return readArrayBufferWithLimit(response, validation.maxBytes);
}

export async function getDriveTextFile(
  fileId: string,
  maxBytes = MAX_TEXT_FILE_BYTES,
  signal?: AbortSignal,
): Promise<string> {
  const safeId = assertValidFileId(fileId);
  const url = `${DRIVE_API_BASE}/${encodeURIComponent(safeId)}?alt=media&supportsAllDrives=true`;
  const response = await fetchDriveAuthorized(url, {
    method: 'GET',
    signal,
    timeoutMs: API_REQUEST_TIMEOUT_MS,
  });

  if (!response.ok) {
    await response.body?.cancel().catch(() => {});
    throw new Error(`Google Drive text fetch failed: HTTP ${response.status}`);
  }

  return readTextWithLimit(response, maxBytes);
}

/**
 * Fetches the current Drive Changes API `startPageToken`.
 * Returns `null` on non-abort failure so full folder scans degrade gracefully.
 */
export async function getStartPageToken(signal?: AbortSignal): Promise<string | null> {
  const url = new URL(`${DRIVE_CHANGES_API_BASE}/startPageToken`);
  url.searchParams.set('supportsAllDrives', 'true');
  url.searchParams.set('includeItemsFromAllDrives', 'true');
  try {
    const data = await fetchDriveJsonWithRetry<{ startPageToken?: string }>(url.toString(), signal);
    const token = typeof data.startPageToken === 'string' ? data.startPageToken.trim() : '';
    return token || null;
  } catch (error) {
    if (isAbortError(error)) throw error;
    logger.warn('[GDriveClient] Failed to fetch changes startPageToken; fast-path disabled for this scan:', error);
    return null;
  }
}

/**
 * Checks whether any Drive change since `payload.pageToken` touched a known
 * music folder or file. Safely falls back to `rescan-required` on expired/invalid
 * tokens (HTTP 400/410) or when the change stream exceeds `MAX_CHANGE_PAGES`.
 */
export async function checkFolderChanges(
  payload: GDriveChangesCheckPayload,
  signal?: AbortSignal,
): Promise<GDriveChangesCheckResult> {
  const initialToken = payload.pageToken.trim();
  if (!initialToken) {
    return { status: 'rescan-required' };
  }

  const knownFolders = new Set(payload.knownFolderIds);
  const knownFiles = new Set(payload.knownFileIds);
  const usedTokens = new Set<string>();
  let currentToken: string | undefined = initialToken;
  let pagesFetched = 0;
  let relevantChangeDetected = false;

  while (currentToken) {
    if (signal?.aborted) {
      throw new DOMException('The operation was aborted.', 'AbortError');
    }
    if (usedTokens.has(currentToken) || pagesFetched >= MAX_CHANGE_PAGES) {
      return { status: 'rescan-required' };
    }
    usedTokens.add(currentToken);

    const url = new URL(DRIVE_CHANGES_API_BASE);
    url.searchParams.set('pageToken', currentToken);
    url.searchParams.set('pageSize', String(PAGE_SIZE));
    url.searchParams.set('includeRemoved', 'true');
    url.searchParams.set('supportsAllDrives', 'true');
    url.searchParams.set('includeItemsFromAllDrives', 'true');
    url.searchParams.set(
      'fields',
      'nextPageToken,newStartPageToken,changes(fileId,removed,file(id,parents,trashed,mimeType))',
    );

    let data: DriveChangesListResponse;
    try {
      data = await fetchDriveJsonWithRetry<DriveChangesListResponse>(url.toString(), signal);
    } catch (error) {
      if (isAbortError(error)) throw error;
      if (error instanceof DriveApiHttpError && (error.status === 400 || error.status === 410)) {
        logger.info(`[GDriveClient] Changes pageToken expired/invalid (HTTP ${error.status}); rescan required`);
        return { status: 'rescan-required' };
      }
      throw error;
    }

    pagesFetched += 1;

    for (const change of data.changes ?? []) {
      const changedId = change.fileId ?? change.file?.id;
      if (changedId && (knownFolders.has(changedId) || knownFiles.has(changedId))) {
        relevantChangeDetected = true;
        break;
      }
      const parents = change.file?.parents;
      if (Array.isArray(parents) && parents.some(parentId => knownFolders.has(parentId))) {
        relevantChangeDetected = true;
        break;
      }
    }

    if (data.nextPageToken) {
      if (relevantChangeDetected) {
        return { status: 'changed' };
      }
      if (pagesFetched >= MAX_CHANGE_PAGES) {
        return { status: 'rescan-required' };
      }
      currentToken = data.nextPageToken;
    } else {
      const newStartPageToken = typeof data.newStartPageToken === 'string' && data.newStartPageToken.trim()
        ? data.newStartPageToken.trim()
        : undefined;
      return {
        status: relevantChangeDetected ? 'changed' : 'unchanged',
        ...(newStartPageToken ? { newStartPageToken } : {}),
      };
    }
  }

  return { status: 'rescan-required' };
}

// ---- Layer B: File Discovery Strategy (drive.readonly recursive scan) ------

/** Drive's alias for the account's own `My Drive` root. */
const ROOT_FOLDER_ID = 'root';

interface FolderListing {
  folders: GDriveFolderItem[];
  /** How many entries are folder shortcuts resolved to their target. */
  shortcutCount: number;
}

/**
 * Lists the child folders of one Drive folder (plain folders and folder
 * shortcuts, resolved and de-duplicated by target id).
 */
async function listFolderChildren(parentId: string, signal?: AbortSignal): Promise<FolderListing> {
  const foldersById = new Map<string, GDriveFolderItem>();
  let shortcutCount = 0;
  const usedPageTokens = new Set<string>();
  let pagesFetched = 0;
  let pageToken: string | undefined;

  do {
    if (signal?.aborted) {
      throw new DOMException('The operation was aborted.', 'AbortError');
    }
    if (pageToken) usedPageTokens.add(pageToken);
    const query = `'${parentId}' in parents and trashed = false`
      + ` and (mimeType = '${FOLDER_MIME_TYPE}' or mimeType = '${SHORTCUT_MIME_TYPE}')`;
    const url = new URL(DRIVE_API_BASE);
    url.searchParams.set('q', query);
    url.searchParams.set('fields', 'nextPageToken, files(id, name, mimeType, shortcutDetails(targetId, targetMimeType))');
    url.searchParams.set('orderBy', 'name');
    url.searchParams.set('pageSize', String(PAGE_SIZE));
    url.searchParams.set('supportsAllDrives', 'true');
    url.searchParams.set('includeItemsFromAllDrives', 'true');
    if (pageToken) {
      url.searchParams.set('pageToken', pageToken);
    }

    const data = await fetchDriveJsonWithRetry<DriveListResponse>(url.toString(), signal);
    for (const item of data.files ?? []) {
      const entry = resolveFolderEntry(item);
      if (!entry || foldersById.has(entry.id)) continue;
      if (item.mimeType === SHORTCUT_MIME_TYPE) shortcutCount += 1;
      foldersById.set(entry.id, entry);
    }
    pagesFetched += 1;
    pageToken = nextPageTokenGuarded(data, usedPageTokens, pagesFetched, 'folder');
  } while (pageToken);

  return {
    folders: [...foldersById.values()].sort((a, b) => a.name.localeCompare(b.name)),
    shortcutCount,
  };
}

export class RecursiveFolderDiscoveryStrategy implements GDriveDiscoveryStrategy {
  readonly mode = 'drive.readonly' as const;

  async listFolders(parentId = ROOT_FOLDER_ID, signal?: AbortSignal): Promise<GDriveFolderItem[]> {
    const safeParentId = assertValidFileId(parentId, 'parentId');
    let listing = await listFolderChildren(safeParentId, signal);
    let viaShortcut = false;

    // An empty non-root listing may be the id of a folder shortcut itself (e.g.
    // a music root saved before browsing resolved shortcuts); list its target.
    if (listing.folders.length === 0 && safeParentId !== ROOT_FOLDER_ID) {
      const targetId = await resolveFolderShortcutTarget(safeParentId, signal);
      if (targetId) {
        viaShortcut = true;
        listing = await listFolderChildren(targetId, signal);
      }
    }

    // Deliberately narrow: only the parent id and counts, never tokens/account data.
    logger.info(
      `[GDriveClient] listFolders parent=${safeParentId}`
      + `${viaShortcut ? ' (via shortcut)' : ''} -> ${listing.folders.length} folder(s)`
      + (listing.shortcutCount > 0 ? `, ${listing.shortcutCount} folder shortcut(s)` : ''),
    );
    return listing.folders;
  }

  async scanAudioFiles(folderId: string, signal?: AbortSignal): Promise<GDriveScanResult> {
    const requestedFolderId = assertValidFileId(folderId, 'folderId');
    // Capture startPageToken BEFORE walking folders so edits made mid-scan are never missed.
    const startPageToken = await getStartPageToken(signal);
    const rootId = await resolveMusicRootFolder(requestedFolderId, signal);
    const visited = new Set<string>([rootId]);
    const queue: string[] = [rootId];
    const discovered: GDriveAudioFile[] = [];
    // Set when the folder cap stops the walk before every sub-folder is listed.
    let truncated = false;
    // Folder shortcuts are followed to their target folder (see resolveFolderEntry).
    let folderShortcuts = 0;
    // Any shortcut (root, subfolder, or file) disables the changes.list fast-path.
    let hasShortcuts = rootId !== requestedFolderId;

    while (queue.length > 0) {
      if (signal?.aborted) {
        throw new DOMException('The operation was aborted.', 'AbortError');
      }
      const currentFolderId = queue.shift()!;
      const folderAudio: GDriveAudioFile[] = [];
      const lrcByStem = new Map<string, string>();
      const usedPageTokens = new Set<string>();
      let pagesFetched = 0;
      let pageToken: string | undefined;

      do {
        if (signal?.aborted) {
          throw new DOMException('The operation was aborted.', 'AbortError');
        }
        if (pageToken) usedPageTokens.add(pageToken);
        const query = `'${currentFolderId}' in parents and trashed = false`;
        const url = new URL(DRIVE_API_BASE);
        url.searchParams.set('q', query);
        url.searchParams.set('fields', 'nextPageToken, files(id, name, mimeType, size, modifiedTime, md5Checksum, parents, shortcutDetails(targetId, targetMimeType))');
        url.searchParams.set('pageSize', String(PAGE_SIZE));
        url.searchParams.set('supportsAllDrives', 'true');
        url.searchParams.set('includeItemsFromAllDrives', 'true');
        if (pageToken) {
          url.searchParams.set('pageToken', pageToken);
        }

        const data = await fetchDriveJsonWithRetry<DriveListResponse>(url.toString(), signal);
        for (const item of data.files ?? []) {
          if (!item.id || !item.name || !isValidGDriveFileId(item.id)) continue;

          if (item.mimeType === SHORTCUT_MIME_TYPE) {
            hasShortcuts = true;
          }

          if (item.mimeType === FOLDER_MIME_TYPE || item.mimeType === SHORTCUT_MIME_TYPE) {
            // A shortcut to a folder must be walked through its target id; the
            // shortcut's own id has no children.
            const targetFolderId = resolveFolderEntry(item)?.id ?? null;
            if (!targetFolderId || visited.has(targetFolderId)) continue;
            if (visited.size >= MAX_SCAN_FOLDERS) {
              // Never present a partial walk as a complete listing: the caller
              // would treat every unvisited sub-folder as deleted.
              truncated = true;
              continue;
            }
            if (item.mimeType === SHORTCUT_MIME_TYPE) folderShortcuts += 1;
            visited.add(targetFolderId);
            queue.push(targetFolderId);
            continue;
          }

          const lowerName = item.name.toLowerCase();
          if (lowerName.endsWith('.lrc')) {
            const stem = stripExtensionLower(item.name);
            if (!lrcByStem.has(stem)) {
              lrcByStem.set(stem, item.id);
            }
            continue;
          }

          if (isGDriveAudioFileName(item.name)) {
            const parsedSize = item.size ? Number.parseInt(item.size, 10) : 0;
            folderAudio.push({
              id: item.id,
              name: item.name,
              mimeType: item.mimeType || 'application/octet-stream',
              size: Number.isFinite(parsedSize) && parsedSize >= 0 ? parsedSize : 0,
              modifiedTime: item.modifiedTime || '',
              md5Checksum: item.md5Checksum || '',
              parentId: item.parents?.[0] || currentFolderId,
            });
          }
        }
        pagesFetched += 1;
        pageToken = nextPageTokenGuarded(data, usedPageTokens, pagesFetched, 'file');
      } while (pageToken);

      // Attach same-directory sidecar .lrc files matched by base filename.
      for (const audio of folderAudio) {
        const lrcId = lrcByStem.get(stripExtensionLower(audio.name));
        if (lrcId) {
          audio.lrcFileId = lrcId;
        }
        discovered.push(audio);
      }
    }

    if (truncated) {
      logger.warn(`[GDriveClient] Folder scan stopped at the ${MAX_SCAN_FOLDERS}-folder limit; the listing is incomplete`);
    }
    logger.info(
      `[GDriveClient] Scanned ${visited.size} folders, found ${discovered.length} audio files`
      + (folderShortcuts > 0 ? `, followed ${folderShortcuts} folder shortcut(s)` : '')
      + (truncated ? ' (truncated)' : ''),
    );
    return {
      files: discovered,
      truncated,
      foldersScanned: visited.size,
      ...(startPageToken ? { startPageToken } : {}),
      visitedFolderIds: [...visited],
      hasShortcuts,
    };
  }
}

export class GDriveClient {
  /** The folder scan currently running in the main process, if any. */
  private activeScan: { controller: AbortController } | null = null;

  constructor(
    private readonly discovery: GDriveDiscoveryStrategy = new RecursiveFolderDiscoveryStrategy(),
  ) {}

  /**
   * Aborts the in-flight folder scan. Returns whether there was one, so the
   * renderer can report a real cancellation without guessing.
   */
  cancelScan(): boolean {
    const active = this.activeScan;
    if (!active) return false;
    this.activeScan = null;
    active.controller.abort();
    logger.info('[GDriveClient] Folder scan cancelled');
    return true;
  }

  listFolders(parentId?: string, signal?: AbortSignal): Promise<GDriveFolderItem[]> {
    return this.discovery.listFolders(parentId, signal);
  }

  /**
   * Recursively lists the audio files under a folder. Starting a scan aborts any
   * previous one (a newer listing supersedes an older one), and `cancelScan()`
   * aborts it from outside, e.g. when the account or music folder changes.
   */
  async scanAudioFiles(folderId: string, signal?: AbortSignal): Promise<GDriveScanResult> {
    this.cancelScan();
    const controller = new AbortController();
    this.activeScan = { controller };
    const combined = signal ? AbortSignal.any([controller.signal, signal]) : controller.signal;
    try {
      return await this.discovery.scanAudioFiles(folderId, combined);
    } finally {
      if (this.activeScan?.controller === controller) this.activeScan = null;
    }
  }

  getRange(fileId: string, start: number, end: number, signal?: AbortSignal): Promise<ArrayBuffer> {
    return getDriveFileRange(fileId, start, end, signal);
  }

  getTextFile(fileId: string, maxBytes = MAX_TEXT_FILE_BYTES, signal?: AbortSignal): Promise<string> {
    return getDriveTextFile(fileId, maxBytes, signal);
  }

  checkChanges(payload: GDriveChangesCheckPayload, signal?: AbortSignal): Promise<GDriveChangesCheckResult> {
    return checkFolderChanges(payload, signal);
  }

  fetchMediaStream(fileId: string, options?: MediaStreamRequestOptions): Promise<Response> {
    return fetchDriveMediaStream(fileId, options);
  }
}

export const gdriveClient = new GDriveClient();

export { isAbortError };

/**
 * Process-neutral types and validation helpers for the Google Drive music source.
 *
 * Security boundary: clientSecret, accessToken, refreshToken and OAuth
 * authorization codes never cross into this renderer-visible contract.
 */

export const GDRIVE_CONFIG_SETTING_KEY = 'gdrive-config';
export const GDRIVE_OAUTH_TOKENS_SETTING_KEY = 'gdrive-oauth-tokens';

/** Audio file extensions discovered during Google Drive folder scans. */
export const GDRIVE_AUDIO_EXTENSIONS = [
  '.mp3',
  '.flac',
  '.m4a',
  '.wav',
  '.ogg',
  '.aac',
  '.opus',
  '.wma',
  '.alac',
  '.aiff',
  '.aif',
] as const;

/** Safe character set for Google Drive file/folder IDs (and `'root'`). */
const GDRIVE_FILE_ID_PATTERN = /^[a-zA-Z0-9_-]{1,128}$/;

export function isValidGDriveFileId(fileId: string): boolean {
  return GDRIVE_FILE_ID_PATTERN.test(fileId);
}

/** Track-id prefix that keeps Drive rows distinct from WebDAV (`webdav-`) and local ids. */
export const GDRIVE_TRACK_ID_PREFIX = 'gdrive-';

/** The persisted library identity of a Drive audio file: `gdrive-<fileId>`. */
export function gdriveTrackId(fileId: string): string {
  return `${GDRIVE_TRACK_ID_PREFIX}${fileId}`;
}

/** True for the id of a Drive-backed track. */
export function isGDriveTrackId(trackId: string | undefined | null): trackId is string {
  return typeof trackId === 'string' && trackId.startsWith(GDRIVE_TRACK_ID_PREFIX);
}

/** The Drive file id carried by a `gdrive-<fileId>` track id, or null. */
export function gdriveFileIdFromTrackId(trackId: string | undefined | null): string | null {
  if (!isGDriveTrackId(trackId)) return null;
  const fileId = trackId.slice(GDRIVE_TRACK_ID_PREFIX.length);
  return isValidGDriveFileId(fileId) ? fileId : null;
}

/**
 * Stable cover-file id for a Drive audio file.
 *
 * Must stay in step with `computeGDriveCoverId` in
 * electron/utils/webdavCoverId.ts: the startup cover cleanup only keeps files
 * whose id it can recompute from the live track ids.
 */
export function gdriveCoverId(fileId: string): string {
  return `${GDRIVE_TRACK_ID_PREFIX}${stableCoverHash(fileId)}-${fileId}`;
}

/** Same base36 string hash the WebDAV cover ids use, so both processes agree. */
function stableCoverHash(value: string): string {
  return Math.abs([...value].reduce((h, c) => ((h << 5) - h) + c.charCodeAt(0), 0)).toString(36);
}

/** Audio-stream URL forwarded by the main-process `gdrive://` protocol. */
export function gdriveStreamUrl(fileId: string): string {
  return `gdrive://file/${encodeURIComponent(fileId)}`;
}

export function isGDriveAudioFileName(name: string): boolean {
  const lower = name.toLowerCase();
  return GDRIVE_AUDIO_EXTENSIONS.some(ext => lower.endsWith(ext));
}

export type GDriveAuthErrorCode =
  | 'NOT_CONFIGURED'
  | 'NOT_AUTHORIZED'
  | 'REAUTH_REQUIRED'
  | 'AUTH_CANCELLED'
  | 'AUTH_TIMEOUT'
  | 'AUTH_FAILED';

/** Renderer-safe Google Drive configuration & authorization status. */
export interface GDriveStatus {
  configured: boolean;
  hasClientSecret: boolean;
  authorized: boolean;
  accountEmail: string | null;
  clientId: string;
  folderId: string | null;
  folderName: string | null;
}

export interface GDriveSaveConfigPayload {
  clientId?: string | undefined;
  /** Optional; empty/omitted preserves the existing secret unless clearClientSecret is true. */
  clientSecret?: string | undefined;
  clearClientSecret?: boolean | undefined;
  folderId?: string | null | undefined;
  folderName?: string | null | undefined;
}

export interface GDriveDisconnectOptions {
  /** When true, also removes stored clientId/clientSecret/folder config. Default false. */
  clearConfig?: boolean | undefined;
}

export interface GDriveFolderItem {
  id: string;
  name: string;
}

export interface GDriveAudioFile {
  id: string;
  name: string;
  mimeType: string;
  size: number;
  modifiedTime: string;
  md5Checksum: string;
  parentId: string;
  lrcFileId?: string | undefined;
}

/**
 * Result of a recursive Drive folder scan.
 *
 * A scan that had to stop early (folder cap) reports `truncated`, and callers
 * must treat that listing as incomplete: applying it would delete every track
 * that lives in a folder the walk never reached.
 */
export interface GDriveScanResult {
  files: GDriveAudioFile[];
  /** True when the folder limit stopped the walk before every sub-folder was read. */
  truncated: boolean;
  /** Folders actually listed (the root included). */
  foldersScanned: number;
  /** Drive Changes API startPageToken captured BEFORE walking folders. */
  startPageToken?: string | undefined;
  /** All folder IDs visited during the scan (root + subfolders). */
  visitedFolderIds?: string[] | undefined;
  /** True when any shortcut (file or folder) was encountered during the scan. */
  hasShortcuts?: boolean | undefined;
}

export interface GDriveChangesCheckPayload {
  pageToken: string;
  knownFolderIds: string[];
  knownFileIds: string[];
}

export type GDriveChangesCheckStatus = 'unchanged' | 'changed' | 'rescan-required';

export interface GDriveChangesCheckResult {
  status: GDriveChangesCheckStatus;
  newStartPageToken?: string | undefined;
}

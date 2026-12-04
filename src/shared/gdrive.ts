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

import type { SyncedLyricLine } from '../../types';
import type { GDriveAudioFile } from '../../shared/gdrive';

/**
 * Renderer-side cache shapes for the Google Drive music source. Nothing here
 * is ever sent to the main process; Drive credentials live there only.
 */

/** Parsed tags for one Drive audio file, keyed in IndexedDB by its file id. */
export interface GDriveCachedMetadata {
  title: string;
  artist: string;
  album: string;
  duration: number;
  /** `cover://` URL of the locally stored cover, when one was parsed. */
  coverUrl?: string | undefined;
  lyrics?: string | undefined;
  syncedLyrics?: SyncedLyricLine[] | undefined;
  /** Listing fingerprint; a mismatch invalidates the entry. */
  size: number;
  modifiedTime: string;
  md5Checksum: string;
}

/**
 * One entry of the last Drive listing. The sidecar `.lrc` id is part of the
 * fingerprint so adding or removing lyrics next to an unchanged audio file
 * still shows up as a change.
 */
export interface GDriveFileSnapshotEntry {
  size: number;
  modifiedTime: string;
  md5Checksum: string;
  lrcFileId: string;
}

/** Result of diffing a fresh Drive listing against the stored snapshot. */
export interface GDriveFileDiff {
  added: GDriveAudioFile[];
  changed: GDriveAudioFile[];
  unchanged: GDriveAudioFile[];
  removedIds: string[];
}

/** Persisted Drive Changes API cursor for O(1) unchanged-library fast path. */
export interface GDriveSyncCursor {
  folderId: string;
  pageToken: string;
  visitedFolderIds: string[];
  hasShortcuts: boolean;
  files: GDriveAudioFile[];
}

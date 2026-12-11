/**
 * Cover-file retention model for the startup cleanup child process.
 *
 * Cleanup deletes cover files that no library track references. Provider covers
 * carry a hash prefix (`gdrive-<hash>-<fileId>`, `<hash>-<webdavPath>`), and the
 * hash must not decide whether a live cover survives: an older build, a future
 * algorithm change or a deprecated id scheme would make the recomputed name
 * differ from the file on disk and the cleanup would delete a cover that is
 * still in use. Live Drive tracks are therefore matched by their file id suffix
 * as well, which is stable regardless of the hash.
 *
 * This module has no Electron dependency because cleanup.js is launched with
 * `child_process.fork()` and imports it from the forked process.
 */

import { computeGDriveCoverId, computeWebdavCoverId, sanitizeTrackId } from './webdavCoverId';

const GDRIVE_TRACK_ID_PREFIX = 'gdrive-';

export interface ActiveCoverIds {
  /** Exact cover-file base names that must be kept as-is. */
  exact: Set<string>;
  /** Lower-cased Drive file ids whose cover file may carry any hash prefix. */
  gdriveFileIds: Set<string>;
}

/**
 * Collects every cover file name that the startup cleanup must keep.
 *
 * - track ids contribute their sanitized id plus the WebDAV/Drive cover ids the
 *   current algorithm derives for them;
 * - persisted `cover://` file ids (from the library rows) are trusted verbatim,
 *   so a cover written by any past scheme is still recognized.
 */
export function collectActiveCoverIds(
  trackIds: readonly string[],
  coverFileIds: readonly string[] = [],
): ActiveCoverIds {
  const exact = new Set<string>();
  const gdriveFileIds = new Set<string>();

  for (const id of trackIds) {
    if (typeof id !== 'string' || !id) continue;
    exact.add(sanitizeTrackId(id));
    const webdavCover = computeWebdavCoverId(id);
    if (webdavCover) exact.add(webdavCover);
    if (id.startsWith(GDRIVE_TRACK_ID_PREFIX)) {
      const fileId = id.slice(GDRIVE_TRACK_ID_PREFIX.length);
      if (fileId) gdriveFileIds.add(fileId.toLowerCase());
      const gdriveCover = computeGDriveCoverId(id);
      if (gdriveCover) exact.add(gdriveCover);
    }
  }

  for (const coverId of coverFileIds) {
    if (typeof coverId !== 'string' || !coverId) continue;
    exact.add(sanitizeTrackId(coverId));
  }

  return { exact, gdriveFileIds };
}

function endsWithDriveFileId(lowerBaseName: string, fileId: string): boolean {
  if (!lowerBaseName.endsWith(fileId)) return false;
  const separatorIndex = lowerBaseName.length - fileId.length - 1;
  // `gdrive-<hash>-<fileId>`: the id must start a new segment.
  return separatorIndex >= 0 && lowerBaseName[separatorIndex] === '-';
}

/**
 * True when a cover file (base name without extension) belongs to the library.
 * Drive covers survive hash drift because the file id suffix is the stable part.
 * When no Drive track is active at all (restore still running, or the provider
 * was signed out) the cleanup cannot judge a Drive cover, so it keeps it: the
 * cost of a stale image is far lower than deleting the covers of a live library.
 * Everything unmatched is an orphan and may be deleted.
 */
export function isActiveCoverFileName(fileBaseName: string, active: ActiveCoverIds): boolean {
  if (typeof fileBaseName !== 'string' || !fileBaseName) return false;
  if (active.exact.has(fileBaseName)) return true;
  if (!fileBaseName.startsWith(GDRIVE_TRACK_ID_PREFIX)) return false;
  if (active.gdriveFileIds.size === 0) return true;
  const lower = fileBaseName.toLowerCase();
  for (const fileId of active.gdriveFileIds) {
    if (endsWithDriveFileId(lower, fileId)) return true;
  }
  return false;
}

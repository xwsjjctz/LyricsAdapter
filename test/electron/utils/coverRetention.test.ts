import { describe, expect, it } from 'vitest';
import {
  collectActiveCoverIds,
  isActiveCoverFileName,
} from '../../../electron/utils/coverRetention';
import {
  computeGDriveCoverId,
  computeWebdavCoverId,
  sanitizeTrackId,
} from '../../../electron/utils/webdavCoverId';
import { gdriveCoverId } from '../../../src/shared/gdrive';
import { coverFileIdFromUrl } from '../../../src/services/covers/coverUrl';

/**
 * Startup cleanup must never delete a cover file a live track still points at.
 * Provider covers carry a hash prefix, and the hash must not decide retention:
 * files written by an older id scheme (or by a future algorithm change) stay in
 * use. These cases mirror what `save-cover-thumbnail` actually writes.
 */

const MIXED_CASE_FILE_ID = '1AbCdEfGhIjKlMnOpQrStUvWxYz0123456';

function coverBaseName(trackId: string): string {
  const id = computeGDriveCoverId(trackId);
  if (!id) throw new Error('expected a Drive cover id');
  return id;
}

describe('collectActiveCoverIds / isActiveCoverFileName', () => {
  it('keeps the exact cover id the current save path writes', () => {
    const trackId = `gdrive-${MIXED_CASE_FILE_ID}`;
    const written = sanitizeTrackId(gdriveCoverId(MIXED_CASE_FILE_ID));
    const active = collectActiveCoverIds([trackId]);

    expect(coverBaseName(trackId)).toBe(written);
    expect(isActiveCoverFileName(written, active)).toBe(true);
  });

  it('keeps a cover whose hash was written by a different id scheme', () => {
    const trackId = `gdrive-${MIXED_CASE_FILE_ID}`;
    // The real-world filename from the bug report: the hash segment does not
    // match the current algorithm, the Drive file id still does.
    const drifted = sanitizeTrackId(`gdrive-3uh4w99-${MIXED_CASE_FILE_ID}`);
    const active = collectActiveCoverIds([trackId]);

    expect(drifted).not.toBe(coverBaseName(trackId));
    expect(isActiveCoverFileName(drifted, active)).toBe(true);
  });

  it('keeps a cover named by a persisted cover:// URL even when its id is truncated', () => {
    // A Drive id long enough that sanitizeTrackId cuts the name at 64 chars: the
    // suffix no longer matches, so the persisted id passed by the renderer is
    // what protects the file.
    const longFileId = `${MIXED_CASE_FILE_ID}ExtraLongIdentifierPadding`;
    const trackId = `gdrive-${longFileId}`;
    const persistedBase = sanitizeTrackId(gdriveCoverId(longFileId));
    const fromUrl = coverFileIdFromUrl(`cover://${persistedBase}.jpg?v=abc123`);
    const active = collectActiveCoverIds([trackId], fromUrl ? [fromUrl] : []);

    expect(persistedBase.length).toBeLessThanOrEqual(64);
    expect(isActiveCoverFileName(persistedBase, active)).toBe(true);
  });

  it('keeps Drive covers when no Drive track is active yet', () => {
    // Restore may still be running (or the provider was signed out); a cleanup
    // run without any Drive track cannot judge these files, so it keeps them.
    const localOnly = collectActiveCoverIds(['local-1']);

    expect(isActiveCoverFileName(`gdrive-deadbeef-${MIXED_CASE_FILE_ID}`, localOnly)).toBe(true);
    expect(isActiveCoverFileName('gdrive-unknown-whatever', localOnly)).toBe(true);
    // Non-Drive orphans are still pruned.
    expect(isActiveCoverFileName('webdav-orphan-cover', localOnly)).toBe(false);
  });

  it('prunes a Drive cover of a removed file once Drive tracks are active', () => {
    const active = collectActiveCoverIds([`gdrive-${MIXED_CASE_FILE_ID}`]);

    expect(isActiveCoverFileName(`gdrive-deadbeef-${MIXED_CASE_FILE_ID}`, active)).toBe(true);
    expect(isActiveCoverFileName('gdrive-deadbeef-SomeOtherFileId0123456789', active)).toBe(false);
  });

  it('does not treat a bare file-id suffix as a match', () => {
    const active = collectActiveCoverIds(['gdrive-XYZabcdef']);
    // The id must start a new `-` segment; a partial tail is not the same file.
    expect(isActiveCoverFileName('gdrive-12345-XYZabcdef', active)).toBe(true);
    expect(isActiveCoverFileName('gdrive-12345-xyzabcde', active)).toBe(false);
    expect(isActiveCoverFileName('gdrive-12345xxyzabcdef', active)).toBe(false);
  });

  it('keeps WebDAV covers through their exact computed id', () => {
    const trackId = 'webdav-/Music/Artist - Song.flac';
    const active = collectActiveCoverIds([trackId]);
    const webdavCover = computeWebdavCoverId(trackId);

    expect(webdavCover).not.toBeNull();
    expect(isActiveCoverFileName(webdavCover!, active)).toBe(true);
    expect(isActiveCoverFileName(sanitizeTrackId(trackId), active)).toBe(true);
  });

  it('reports a file id parsed from a persisted cover URL', () => {
    expect(coverFileIdFromUrl('cover://gdrive-abc-123.jpg?v=9f8e')).toBe('gdrive-abc-123');
    expect(coverFileIdFromUrl('cover://local-track.webp')).toBe('local-track');
    expect(coverFileIdFromUrl('https://cdn.example/a.jpg')).toBeNull();
    expect(coverFileIdFromUrl('cover://')).toBeNull();
    expect(coverFileIdFromUrl(undefined)).toBeNull();
  });
});

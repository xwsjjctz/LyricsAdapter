import type { Track } from '../../types';
import { supportsEmbeddedWordLyrics } from '../metadata/metadataService';
import { gdriveTrackId, type GDriveAudioFile } from '../../shared/gdrive';
import { parseArtistTitleFromFilename } from '../../shared/audioFileName';
import type {
  GDriveCachedMetadata,
  GDriveFileDiff,
  GDriveFileSnapshotEntry,
} from './types';

/** Pure mapping between Drive listings, cached metadata and library tracks. */

/**
 * Placeholder row for a Drive audio file: the name-derived title shows up
 * instantly, parsed tags and the cover fill in afterwards.
 */
export function fileToGDriveTrack(file: GDriveAudioFile): Track {
  const { artist, title } = parseArtistTitleFromFilename(file.name);
  const modified = Date.parse(file.modifiedTime);
  return {
    id: gdriveTrackId(file.id),
    title,
    artist,
    album: 'Unknown Album',
    duration: 0,
    coverUrl: '',
    audioUrl: '',
    source: 'gdrive',
    gdriveFileId: file.id,
    ...(file.lrcFileId ? { gdriveLrcFileId: file.lrcFileId } : {}),
    fileName: file.name,
    fileSize: file.size,
    // Drive's modifiedTime doubles as the cloud slot's ordering key, exactly
    // like WebDAV's getlastmodified. Unparseable values sort first.
    lastModified: Number.isFinite(modified) ? modified : 0,
  };
}

/** Applies parsed tags, duration and cover to a placeholder row. */
export function enrichGDriveTrack(track: Track, meta: GDriveCachedMetadata): Track {
  return {
    ...track,
    title: meta.title || track.title,
    artist: meta.artist || track.artist,
    album: meta.album || track.album,
    duration: meta.duration || track.duration,
    coverUrl: meta.coverUrl ?? track.coverUrl,
    ...(meta.lyrics !== undefined ? { lyrics: meta.lyrics } : {}),
    ...(meta.syncedLyrics !== undefined ? { syncedLyrics: meta.syncedLyrics } : {}),
  };
}

/** A cached entry is reusable while the listing fingerprint still matches. */
export function isGDriveCacheValid(
  meta: GDriveCachedMetadata | null | undefined,
  file: GDriveAudioFile,
  refreshEmbeddedLyrics = true,
): boolean {
  if (!meta) return false;
  return meta.size === file.size
    && meta.modifiedTime === file.modifiedTime
    && meta.md5Checksum === file.md5Checksum
    && (!refreshEmbeddedLyrics || meta.embeddedWordLyricsScanned === true || !supportsEmbeddedWordLyrics(file.name));
}

/** The listing fingerprint recorded after a consistent scan. */
export function buildGDriveSnapshot(
  files: readonly GDriveAudioFile[],
): Record<string, GDriveFileSnapshotEntry> {
  const snapshot: Record<string, GDriveFileSnapshotEntry> = {};
  for (const file of files) {
    snapshot[file.id] = {
      size: file.size,
      modifiedTime: file.modifiedTime,
      md5Checksum: file.md5Checksum,
      lrcFileId: file.lrcFileId ?? '',
    };
  }
  return snapshot;
}

/**
 * Diffs a fresh listing against the stored snapshot. `md5Checksum` catches
 * re-uploads that keep size and mtime, and `lrcFileId` catches a sidecar lyric
 * file added or removed next to otherwise unchanged audio.
 */
export function diffGDriveFiles(
  files: readonly GDriveAudioFile[],
  snapshot: Record<string, GDriveFileSnapshotEntry> | null,
): GDriveFileDiff {
  const added: GDriveAudioFile[] = [];
  const changed: GDriveAudioFile[] = [];
  const unchanged: GDriveAudioFile[] = [];

  for (const file of files) {
    const previous = snapshot?.[file.id];
    if (!previous) {
      added.push(file);
      continue;
    }
    const sameFingerprint = previous.size === file.size
      && previous.modifiedTime === file.modifiedTime
      && previous.md5Checksum === file.md5Checksum
      && previous.lrcFileId === (file.lrcFileId ?? '');
    if (sameFingerprint) {
      unchanged.push(file);
    } else {
      changed.push(file);
    }
  }

  const liveIds = new Set(files.map(file => file.id));
  const removedIds = Object.keys(snapshot ?? {}).filter(id => !liveIds.has(id));

  return { added, changed, unchanged, removedIds };
}

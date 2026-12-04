import { logger } from '../logger';
import { getDesktopAPIAsync } from '../desktopAdapter';
import { gdriveCoverId, type GDriveAudioFile } from '../../shared/gdrive';
import { parseCoverFromRange, parseMetadataFromBuffer, parseVorbisComment } from '../metadata/metadataService';
import { parseLRCLyrics } from '../../shared/lrcParser';
import { blobUrlToDataUrl } from '../webdav/coverStore';
import type { SyncedLyricLine } from '../../types';
import type { GDriveCachedMetadata } from './types';

/**
 * Reads Drive audio over short HTTP ranges so a track never has to be
 * downloaded to show its tags or cover. Everything here stays renderer-side;
 * the main process only serves the authenticated byte ranges.
 */

/** Bytes read from the start of an audio file to parse its tags. */
const HEADER_RANGE_BYTES = 1024 * 1024;
const HEADER_RETRIES = 2;
/** Drive `.lrc` sidecars are small; a larger file is not a lyric sheet. */
const MAX_LYRIC_BYTES = 2 * 1024 * 1024;

export interface GDriveLyrics {
  lyrics: string;
  syncedLyrics?: SyncedLyricLine[] | undefined;
}

async function readRange(fileId: string, start: number, end: number): Promise<ArrayBuffer | null> {
  const api = await getDesktopAPIAsync();
  if (!api) return null;
  for (let attempt = 0; attempt <= HEADER_RETRIES; attempt++) {
    try {
      const result = await api.gdriveGetRange(fileId, start, end);
      if (result.success && result.data) return result.data;
      logger.warn('[GDriveReader] Range fetch rejected (attempt ' + (attempt + 1) + '):', result.error);
    } catch (error) {
      logger.warn('[GDriveReader] Range fetch failed (attempt ' + (attempt + 1) + '):', error);
    }
    if (attempt < HEADER_RETRIES) {
      await new Promise(resolve => setTimeout(resolve, 1000 * (attempt + 1)));
    }
  }
  return null;
}

/**
 * Stores a parsed cover in the app's cover cache and returns its `cover://`
 * URL. The id must match `computeGDriveCoverId` in the main process, or the
 * startup cover cleanup would delete it again.
 */
async function storeGDriveCoverLocally(dataUrl: string, fileId: string): Promise<string> {
  if (!dataUrl.startsWith('data:')) return '';
  const api = await getDesktopAPIAsync();
  if (!api?.saveCoverThumbnail) return dataUrl;
  const mime = dataUrl.match(/^data:(image\/[\w.+-]+);base64,/i)?.[1];
  const base64 = dataUrl.match(/^data:image\/[\w.+-]+;base64,(.+)$/i)?.[1];
  if (!mime || !base64) {
    logger.warn('[GDriveReader] Cover data URL not recognised for', fileId);
    return '';
  }
  try {
    const result = await api.saveCoverThumbnail({ id: gdriveCoverId(fileId), data: base64, mime });
    if (result?.success && result.coverUrl) return result.coverUrl;
    logger.warn('[GDriveReader] saveCoverThumbnail failed:', result?.error);
  } catch (error) {
    logger.warn('[GDriveReader] Failed to store cover on disk:', error);
  }
  return dataUrl;
}

/** Cover from the header buffer, fetching a truncated picture block separately. */
async function readCoverFromHeader(
  file: GDriveAudioFile,
  parsed: ReturnType<typeof parseMetadataFromBuffer>,
): Promise<string> {
  let coverBlob = parsed.coverUrl || '';
  if (!coverBlob && parsed.coverNeededRange) {
    const { offset, length } = parsed.coverNeededRange;
    const coverBuffer = await readRange(file.id, offset, offset + length);
    if (coverBuffer) coverBlob = parseCoverFromRange(coverBuffer, file.name, offset);
  }
  if (!coverBlob) return '';
  const dataUrl = await blobUrlToDataUrl(coverBlob);
  if (!dataUrl.startsWith('data:')) return '';
  return storeGDriveCoverLocally(dataUrl, file.id);
}

/** Parses tags, duration, embedded lyrics and the cover of one Drive audio file. */
export async function readGDriveMetadata(file: GDriveAudioFile): Promise<GDriveCachedMetadata> {
  const base: GDriveCachedMetadata = {
    title: '',
    artist: '',
    album: '',
    duration: 0,
    size: file.size,
    modifiedTime: file.modifiedTime,
    md5Checksum: file.md5Checksum,
  };

  const buffer = await readRange(file.id, 0, HEADER_RANGE_BYTES);
  if (!buffer) {
    logger.warn('[GDriveReader] Header fetch returned null for', file.name);
    return base;
  }

  const parsed = parseMetadataFromBuffer(buffer, file.name, file.size);

  // A truncated VORBIS_COMMENT block (long tag set) needs a second read.
  if (parsed.vorbisCommentNeededRange) {
    const { offset, length } = parsed.vorbisCommentNeededRange;
    const commentBuffer = await readRange(file.id, offset, offset + length);
    if (commentBuffer) {
      const comment = parseVorbisComment(commentBuffer);
      if (comment.title) parsed.title = comment.title;
      if (comment.artist) parsed.artist = comment.artist;
      if (comment.album) parsed.album = comment.album;
      if (comment.lyrics) parsed.lyrics = comment.lyrics;
      if (comment.syncedLyrics) parsed.syncedLyrics = comment.syncedLyrics;
    }
  }

  const coverUrl = await readCoverFromHeader(file, parsed);

  return {
    ...base,
    title: parsed.title || '',
    artist: parsed.artist || '',
    album: parsed.album || '',
    duration: parsed.duration || 0,
    ...(coverUrl ? { coverUrl } : {}),
    ...(parsed.lyrics !== undefined ? { lyrics: parsed.lyrics } : {}),
    ...(parsed.syncedLyrics !== undefined ? { syncedLyrics: parsed.syncedLyrics } : {}),
  };
}

/** Fetches and parses a sidecar `.lrc` lyric file. Returns null when unavailable. */
export async function fetchGDriveLyrics(lrcFileId: string): Promise<GDriveLyrics | null> {
  const api = await getDesktopAPIAsync();
  if (!api) return null;
  try {
    const result = await api.gdriveGetText(lrcFileId);
    if (!result.success || typeof result.text !== 'string') {
      logger.warn('[GDriveReader] Lyric fetch failed:', result.error);
      return null;
    }
    const text = result.text.slice(0, MAX_LYRIC_BYTES);
    if (!text.trim()) return null;
    const parsed = parseLRCLyrics(text);
    const plain = parsed.plainText.trim() ? parsed.plainText : text;
    return {
      lyrics: plain,
      ...(parsed.syncedLyrics && parsed.syncedLyrics.length > 0
        ? { syncedLyrics: parsed.syncedLyrics }
        : {}),
    };
  } catch (error) {
    logger.warn('[GDriveReader] Lyric fetch failed:', error);
    return null;
  }
}

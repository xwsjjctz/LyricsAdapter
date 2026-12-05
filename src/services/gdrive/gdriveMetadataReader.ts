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

/** Initial bytes read from the start of an audio file for fast header parsing. */
const INITIAL_HEADER_BYTES = 256 * 1024;
/** Fallback header size when the initial 256 KB does not yield complete tags/duration. */
const FALLBACK_HEADER_BYTES = 1024 * 1024;
/** Upper cap when expanding past a large ID3v2 header (e.g. big embedded cover art). */
const MAX_EXPANDED_HEADER_BYTES = 2 * 1024 * 1024;
/** Tail window probed for non-faststart M4A/MP4 files whose `moov` atom sits at EOF. */
const TAIL_PROBE_BYTES = 256 * 1024;
const ID3_HEADER_SIZE = 10;
const ID3_MPEG_FRAME_PROBE_BYTES = 16 * 1024;
const HEADER_RETRIES = 2;
/** Drive `.lrc` sidecars are small; a larger file is not a lyric sheet. */
const MAX_LYRIC_BYTES = 2 * 1024 * 1024;

/**
 * Parses an ID3v2.2/v2.3/v2.4 header's synchsafe tag size (excluding the 10-byte
 * header itself), or returns null if the buffer does not start with a valid ID3v2 header.
 */
function readId3v2TagSize(buffer: ArrayBuffer): number | null {
  if (buffer.byteLength < ID3_HEADER_SIZE) return null;
  const bytes = new Uint8Array(buffer, 0, ID3_HEADER_SIZE);
  // 'I', 'D', '3'
  if (bytes[0] !== 0x49 || bytes[1] !== 0x44 || bytes[2] !== 0x33) return null;
  // v2.2, v2.3, or v2.4
  const majorVersion = bytes[3];
  if (majorVersion !== 2 && majorVersion !== 3 && majorVersion !== 4) return null;
  const b6 = bytes[6] ?? 0;
  const b7 = bytes[7] ?? 0;
  const b8 = bytes[8] ?? 0;
  const b9 = bytes[9] ?? 0;
  // Synchsafe integers always have MSB = 0 in all 4 bytes.
  if ((b6 & 0x80) !== 0 || (b7 & 0x80) !== 0 || (b8 & 0x80) !== 0 || (b9 & 0x80) !== 0) {
    return null;
  }
  return ((b6 & 0x7f) << 21) | ((b7 & 0x7f) << 14) | ((b8 & 0x7f) << 7) | (b9 & 0x7f);
}

function concatArrayBuffers(first: ArrayBuffer, second: ArrayBuffer): ArrayBuffer {
  const combined = new Uint8Array(first.byteLength + second.byteLength);
  combined.set(new Uint8Array(first), 0);
  combined.set(new Uint8Array(second), first.byteLength);
  return combined.buffer;
}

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

  const initialBytes = file.size > 0
    ? Math.min(file.size, INITIAL_HEADER_BYTES)
    : INITIAL_HEADER_BYTES;
  let buffer = await readRange(file.id, 0, Math.max(0, initialBytes - 1));
  if (!buffer) {
    logger.warn('[GDriveReader] Header fetch returned null for', file.name);
    return base;
  }

  const lowerName = file.name.toLowerCase();
  let parsed = parseMetadataFromBuffer(buffer, file.name, file.size);

  // If the initial 256 KB did not contain complete metadata (e.g. large embedded cover
  // pushing tags/MPEG frames past 256 KB), fetch only the incremental slice [loaded, targetEnd)
  // and concatenate without re-downloading the initial bytes.
  if ((!parsed.duration || !parsed.title) && file.size > buffer.byteLength) {
    let targetEnd = Math.min(file.size, FALLBACK_HEADER_BYTES);
    if (lowerName.endsWith('.mp3')) {
      const id3TagSize = readId3v2TagSize(buffer);
      if (id3TagSize !== null) {
        targetEnd = Math.min(
          file.size,
          Math.max(FALLBACK_HEADER_BYTES, ID3_HEADER_SIZE + id3TagSize + ID3_MPEG_FRAME_PROBE_BYTES),
          MAX_EXPANDED_HEADER_BYTES,
        );
      }
    }

    if (targetEnd > buffer.byteLength) {
      const extraBuffer = await readRange(file.id, buffer.byteLength, targetEnd - 1);
      if (extraBuffer && extraBuffer.byteLength > 0) {
        buffer = concatArrayBuffers(buffer, extraBuffer);
        parsed = parseMetadataFromBuffer(buffer, file.name, file.size);
      }
    }
  }

  // Non-faststart M4A/MP4 files place their `moov` atom at the end of the file.
  if ((lowerName.endsWith('.m4a') || lowerName.endsWith('.mp4')) && !parsed.duration && file.size > buffer.byteLength) {
    const tailStart = Math.max(0, file.size - TAIL_PROBE_BYTES);
    const tailBuffer = await readRange(file.id, tailStart, file.size - 1);
    if (tailBuffer && tailBuffer.byteLength > 0) {
      const tailParsed = parseMetadataFromBuffer(tailBuffer, file.name, file.size);
      if (!parsed.title && tailParsed.title) parsed.title = tailParsed.title;
      if (!parsed.artist && tailParsed.artist) parsed.artist = tailParsed.artist;
      if (!parsed.album && tailParsed.album) parsed.album = tailParsed.album;
      if (!parsed.duration && tailParsed.duration) parsed.duration = tailParsed.duration;
      if (!parsed.coverUrl && tailParsed.coverUrl) parsed.coverUrl = tailParsed.coverUrl;
      if (parsed.lyrics === undefined && tailParsed.lyrics !== undefined) parsed.lyrics = tailParsed.lyrics;
      if (parsed.syncedLyrics === undefined && tailParsed.syncedLyrics !== undefined) parsed.syncedLyrics = tailParsed.syncedLyrics;
    }
  }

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

/**
 * Audio Metadata Service — unified wrapper around music-tag-native.
 *
 * Replaces the hand-parsed binary readers in metadataWorker.ts and
 * coverArtService.ts (renderer), and the former custom writers that
 * lived in electron/utils/metadataUtils.ts (now removed).
 *
 * Uses the native napi-rs binding (MusicFile) for Node.js — runs in
 * the Electron main process so there is no IPC overhead per file.
 */
import type { MetaPicture } from 'music-tag-native';
import fs from 'fs';
import path from 'path';
import { app } from 'electron';
import type { SyncedLyricLine } from '../../../src/types';
import { readM4ATags } from './m4a';
import { parseLRCLyrics, parseLyrics } from '../../../src/shared/lrcParser';
import { readWordLyricsAsync, restoreWordLyrics, snapshotWordLyrics, writeWordLyrics } from './wordLyricsTagService';
import { readSidecarLyrics } from './sidecarLyrics';
import { logger } from '../../logger';

// ── Native binding ───────────────────────────────────────────────────────

type NativeBinding = typeof import('music-tag-native');
let binding: Promise<NativeBinding> | undefined;

/** napi-rs reports a generic "Cannot find native binding"; the actual reasons are chained in `cause`. */
function loadFailureReasons(error: unknown): string {
  const reasons: string[] = [];
  for (let current = error; current instanceof Error && reasons.length < 8; current = current.cause) {
    reasons.push(current.message);
  }
  return reasons.length > 0 ? reasons.join(' <- ') : String(error);
}

/**
 * Loaded on first use, so a binding that cannot load costs metadata reading
 * and writing instead of preventing the app from starting.
 */
function loadBinding(): Promise<NativeBinding> {
  binding ??= import('music-tag-native').catch((error: unknown) => {
    const reasons = loadFailureReasons(error);
    logger.error('[AudioMetadata] Native binding failed to load:', reasons);
    throw new Error(`Audio metadata module failed to load: ${reasons}`, { cause: error });
  });
  return binding;
}

// ── Types ────────────────────────────────────────────────────────────────

export type { SyncedLyricLine, LyricWord as SyncedLyricWord } from '../../../src/types';

export type WordLyricsFormat = 'qrc' | 'yrc';

interface ReadMetadataResult {
  /** On-demand file metadata, not duplicated in the library index. */
  tags?: Record<string, string>;
  bitDepth?: number | null;
  channels?: number | null;
  title: string | undefined;
  artist: string | undefined;
  album: string | undefined;
  lyrics: string | undefined;
  syncedLyrics: SyncedLyricLine[] | undefined;
  /** Raw QRC/YRC payload persisted as a custom tag, for re-parse on re-import. */
  wordLyrics: string | undefined;
  wordLyricsFormat: WordLyricsFormat | undefined;
  /** Duration in seconds (music-tag-native returns ms). */
  duration: number | undefined;
  bitRate: number | undefined;
  sampleRate: number | undefined;
  fileSize: number | undefined;
  /** Base64-encoded cover image data (no prefix). */
  coverData: string | undefined;
  coverMime: string | undefined;
}

interface WriteMetadataInput {
  title: string | undefined;
  artist: string | undefined;
  album: string | undefined;
  lyrics: string | undefined;
  /** Raw QRC/YRC payload to persist as a custom `QRC`/`YRC` field (FLAC) or
   *  `TXXX:QRC`/`TXXX:YRC` frame (MP3). No-op on unsupported formats (m4a). */
  wordLyrics: string | undefined;
  wordLyricsFormat: WordLyricsFormat | undefined;
  /** data: URI, cover:// URI, or http(s) URL. Base64 embedded URIs are
   *  decoded inline; cover:// URIs are read from the covers directory;
   *  http(s) URLs are downloaded. */
  coverDataUri: string | undefined;
}

// Keep malformed custom tags from hiding valid embedded or sidecar LRC.
function parseWordLyrics(wordLyrics: string, format: WordLyricsFormat) {
  try {
    const parsed = parseLyrics('', wordLyrics, format);
    return parsed.syncedLyrics?.some(line => line.words?.length) ? parsed : undefined;
  } catch (e) {
    logger.warn(`[AudioMetadata] Failed to parse ${format} payload:`, e);
    return undefined;
  }
}

// ── Read ─────────────────────────────────────────────────────────────────

export async function readAudioMetadata(filePath: string): Promise<ReadMetadataResult> {
  logger.debug('[AudioMetadata] Reading:', filePath);

  const resolved = path.resolve(filePath);
  const [stats, file, wordLyricsResult, tags] = await Promise.all([
    fs.promises.stat(resolved),
    loadBinding().then(({ MusicFile }) => MusicFile.load(resolved)),
    readWordLyricsAsync(resolved),
    path.extname(resolved).toLowerCase() === '.m4a'
      ? readM4ATags(resolved).catch(error => {
        logger.warn('[AudioMetadata] Could not read extended M4A fields:', error);
        return undefined;
      })
      : undefined,
  ]);
  const fileSize = stats.size;

  let coverData: string | undefined;
  let coverMime: string | undefined;
  if (file.pictures && file.pictures.length > 0 && file.pictures[0]) {
    const pic = file.pictures[0];
    coverMime = pic.mimeType || 'image/jpeg';
    coverData = Buffer.from(pic.data).toString('base64');
  }

  // Embedded lyrics win; a lyric file beside the audio stands in when the tag has none.
  const rawLyrics = file.lyrics || tags?.['LYRICS'] || tags?.['LRC'] || readSidecarLyrics(filePath) || undefined;
  const parsedLyrics = rawLyrics ? parseLRCLyrics(rawLyrics, file.duration ?? undefined) : null;

  // QRC/YRC live in custom fields music-tag-native can't read; pull them via
  // our own FLAC/MP3 header readers. When present they carry the richer per-word
  // timing AND — critically — a complete time axis, so they take precedence
  // over the line-level LRC fallback even for line-only rendering.
  const wordLyrics = wordLyricsResult.wordLyrics || tags?.['QRC'] || tags?.['YRC'];
  const wordLyricsFormat = wordLyricsResult.wordLyricsFormat ?? (tags?.['QRC'] ? 'qrc' : tags?.['YRC'] ? 'yrc' : undefined);
  const parsedWordLyrics = wordLyrics && wordLyricsFormat
    ? parseWordLyrics(wordLyrics, wordLyricsFormat)
    : undefined;

  const result: ReadMetadataResult = {
    ...(tags && { tags, bitDepth: file.bitDepth, channels: file.channels }),
    title: file.title || tags?.['TITLE'] || undefined,
    artist: file.artist || tags?.['ARTIST'] || undefined,
    album: file.album || tags?.['ALBUM'] || undefined,
    lyrics: parsedWordLyrics?.plainText ?? parsedLyrics?.plainText ?? rawLyrics,
    syncedLyrics: parsedWordLyrics?.syncedLyrics?.length
      ? parsedWordLyrics.syncedLyrics
      : parsedLyrics?.syncedLyrics?.length ? parsedLyrics.syncedLyrics : undefined,
    wordLyrics,
    wordLyricsFormat,
    duration: file.duration != null ? file.duration / 1000 : undefined,
    bitRate: file.bitRate ?? undefined,
    sampleRate: file.sampleRate ?? undefined,
    fileSize,
    coverData,
    coverMime,
  };

  logger.debug(
    `[AudioMetadata] ✓ Read: ${path.basename(filePath)} (${result.title ?? 'untitled'}, `
    + `cover=${result.coverData ? `${(result.coverData.length / 1024).toFixed(1)}KB` : 'none'}, `
    + `synced=${result.syncedLyrics?.length ?? 0})`,
  );
  return result;
}

// ── Write ────────────────────────────────────────────────────────────────

export async function writeAudioMetadata(
  filePath: string,
  metadata: WriteMetadataInput,
): Promise<void> {
  logger.info('[AudioMetadata] Writing:', filePath, JSON.stringify(metadata));

  const resolved = path.resolve(filePath);
  const { MusicFile } = await loadBinding();
  const file = await MusicFile.load(resolved);

  if (metadata.title !== undefined) file.title = metadata.title;
  if (metadata.artist !== undefined) file.artist = metadata.artist;
  if (metadata.album !== undefined) file.album = metadata.album;
  if (metadata.lyrics !== undefined) file.lyrics = metadata.lyrics;

  if (metadata.coverDataUri !== undefined) {
    if (metadata.coverDataUri === '') {
      // Remove cover
      file.pictures = null;
    } else {
      const picture = await resolveCover(metadata.coverDataUri);
      if (picture) {
        file.pictures = [picture];
      }
    }
  }

  const storedWordLyrics = snapshotWordLyrics(resolved);
  await file.save();

  // The save drops FLAC's QRC/YRC fields, so put back the ones this write
  // does not replace. QRC/YRC go into the custom tag *after* the main tag
  // write so a failure here never undoes title/artist/album/lyrics/cover;
  // both helpers swallow errors themselves.
  const replacedFormat = metadata.wordLyrics !== undefined ? metadata.wordLyricsFormat : undefined;
  restoreWordLyrics(resolved, storedWordLyrics, replacedFormat);
  if (metadata.wordLyrics !== undefined && metadata.wordLyricsFormat) {
    writeWordLyrics(resolved, metadata.wordLyrics, metadata.wordLyricsFormat);
  }

  logger.info('[AudioMetadata] ✓ Written:', filePath);
}

// ── Cover helpers ────────────────────────────────────────────────────────

/** Extract the flat source filename from raw or content-versioned cover URLs. */
export function coverFileNameFromUri(uri: string): string | null {
  if (!uri.startsWith('cover://')) return null;
  const reference = uri.slice('cover://'.length).split(/[?#]/, 1)[0];
  if (!reference) return null;

  try {
    const decoded = decodeURIComponent(reference);
    if (!/^[a-zA-Z0-9_-]+\.(?:jpe?g|png|webp)$/i.test(decoded)
      || decoded.includes('/')
      || decoded.includes('\\')) return null;
    return decoded;
  } catch {
    return null;
  }
}

async function resolveCover(uri: string): Promise<MetaPicture | null> {
  const { MetaPicture } = await loadBinding();
  const dataUriMatch = uri.match(/^data:([^;]+);base64,(.+)$/);
  if (dataUriMatch) {
    const mimeType = dataUriMatch[1]!;
    const raw = Buffer.from(dataUriMatch[2]!, 'base64');
    return new MetaPicture(mimeType, new Uint8Array(raw));
  }

  if (uri.startsWith('cover://')) {
    const coverFileName = coverFileNameFromUri(uri);
    if (!coverFileName) {
      logger.warn('[AudioMetadata] Invalid cover URI:', uri);
      return null;
    }
    const coverPath = path.join(app.getPath('userData'), 'covers', coverFileName);
    if (fs.existsSync(coverPath)) {
      const raw = fs.readFileSync(coverPath);
      const ext = path.extname(coverPath).toLowerCase();
      const mimeType = ext === '.png'
        ? 'image/png'
        : ext === '.webp' ? 'image/webp' : 'image/jpeg';
      return new MetaPicture(mimeType, new Uint8Array(raw));
    }
    logger.warn('[AudioMetadata] Cover file not found:', coverPath);
    return null;
  }

  // http(s) URL — download
  try {
    const resp = await fetch(uri, {
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        Referer: 'https://y.qq.com/',
      },
    });
    if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
    const buf = Buffer.from(await resp.arrayBuffer());
    const mimeType = resp.headers.get('content-type') || 'image/jpeg';
    return new MetaPicture(mimeType, new Uint8Array(buf));
  } catch (e) {
    logger.error('[AudioMetadata] Failed to download cover:', e);
    return null;
  }
}

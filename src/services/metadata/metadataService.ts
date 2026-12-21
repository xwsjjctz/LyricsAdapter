import { logger } from '../logger';
// parseLRCLyrics 已收敛到 src/shared/lrcParser.ts（全项目唯一真身），
// 此处 re-export 保持 `import { parseLRCLyrics } from './metadataService'` 兼容。
export { parseLRCLyrics, parseLyrics } from '../../shared/lrcParser';
import { parseLRCLyrics, parseLyrics } from '../../shared/lrcParser';
import type { SyncedLyricLine } from '../../types';

interface CoverNeededRange {
  offset: number;
  length: number;
}

/** Result of parsing one audio header window, including ranges a further read must complete. */
export interface ParsedBufferMetadata extends Partial<ParsedMetadata> {
  coverNeededRange?: CoverNeededRange | undefined;
  vorbisCommentNeededRange?: CoverNeededRange | undefined;
  id3TagEnd?: number | undefined;
  flacNextBlockOffset?: number | undefined;
  /**
   * The tag container holding QRC/YRC was not read completely (a Range read failed,
   * came back short, or the tag is larger than the readable window). Callers must not
   * record the file as "embedded word lyrics scanned" in that case.
   */
  lyricTagScanIncomplete?: boolean | undefined;
}

interface BufferParseContext {
  coverNeededRange?: CoverNeededRange | undefined;
  vorbisCommentNeededRange?: CoverNeededRange | undefined;
  bufferOffset: number;
  id3TagEnd?: number | undefined;
  flacNextBlockOffset?: number | undefined;
}

interface ParsedMetadata {
  title: string;
  artist: string;
  album: string;
  duration: number;
  coverUrl: string;
  lyrics: string;
  syncedLyrics?: SyncedLyricLine[] | undefined;
  audioUrl: string;
  file: File;
}

interface WorkerMetadataResult {
  title?: string | undefined;
  artist?: string | undefined;
  album?: string | undefined;
  lyrics?: string | undefined;
  syncedLyrics?: SyncedLyricLine[] | undefined;
  coverData?: ArrayBuffer | undefined;
  coverMime?: string | undefined;
}

let metadataWorker: Worker | null = null;
let metadataWorkerSeq = 0;
const metadataWorkerPending = new Map<number, { resolve: (value: WorkerMetadataResult | null) => void; reject: (reason: unknown) => void }>();
const metadataWorkerCache = new Map<string, WorkerMetadataResult>();
const metadataWorkerInFlight = new Map<string, Promise<WorkerMetadataResult | null>>();
// Each cached result retains its embedded cover ArrayBuffer, which can be
// several MB per track. Keep only the most recent handful: the cache exists to
// avoid re-parsing a file that is parsed twice in quick succession, not as a
// long-lived metadata store (IndexedDB owns that role).
const METADATA_CACHE_LIMIT = 8;

function getWorkerCacheKey(file: File): string {
  return `${file.name}|${file.size}|${file.lastModified}`;
}

function setWorkerCache(key: string, value: WorkerMetadataResult) {
  if (metadataWorkerCache.has(key)) {
    metadataWorkerCache.delete(key);
  }
  metadataWorkerCache.set(key, value);
  while (metadataWorkerCache.size > METADATA_CACHE_LIMIT) {
    const oldestKey = metadataWorkerCache.keys().next().value as string | undefined;
    if (!oldestKey) break;
    metadataWorkerCache.delete(oldestKey);
  }
}

function getMetadataWorker(): Worker | null {
  if (typeof Worker === 'undefined') return null;
  if (!metadataWorker) {
    metadataWorker = new Worker(new URL('./metadataWorker.ts', import.meta.url), { type: 'module' });
    metadataWorker.onmessage = (event: MessageEvent<{ id: number; result?: WorkerMetadataResult; error?: string }>) => {
      const { id, result, error } = event.data;
      const pending = metadataWorkerPending.get(id);
      if (!pending) return;
      metadataWorkerPending.delete(id);
      if (error) {
        pending.reject(new Error(error));
      } else {
        pending.resolve(result || null);
      }
    };
    metadataWorker.onerror = (event) => {
      for (const [, pending] of metadataWorkerPending) {
        pending.reject(event);
      }
      metadataWorkerPending.clear();
      const oldWorker = metadataWorker;
      metadataWorker = null;
      oldWorker?.terminate();
    };
  }
  return metadataWorker;
}

/**
 * 终止 metadata worker 并清理所有待处理请求
 * 页面卸载前调用，防止后台线程泄漏
 */
export function terminateMetadataWorker(): void {
  if (metadataWorker) {
    metadataWorker.terminate();
    metadataWorker = null;
  }
  for (const [, pending] of metadataWorkerPending) {
    pending.reject(new Error('Worker terminated'));
  }
  metadataWorkerPending.clear();
  metadataWorkerCache.clear();
  metadataWorkerInFlight.clear();
  logger.debug('[MetadataService] Worker terminated');
}

async function parseMetadataInWorker(file: File): Promise<WorkerMetadataResult | null> {
  const worker = getMetadataWorker();
  if (!worker) return null;

  const cacheKey = getWorkerCacheKey(file);
  const cached = metadataWorkerCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const inFlight = metadataWorkerInFlight.get(cacheKey);
  if (inFlight) {
    return inFlight;
  }

  const promise = (async () => {
    const buffer = await file.arrayBuffer();
    return new Promise<WorkerMetadataResult | null>((resolve, reject) => {
      const id = ++metadataWorkerSeq;
      metadataWorkerPending.set(id, { resolve, reject });
      worker.postMessage({ id, fileName: file.name, buffer }, [buffer]);
    });
  })();

  metadataWorkerInFlight.set(cacheKey, promise);

  return promise.then((result) => {
    if (result) {
      setWorkerCache(cacheKey, result);
    }
    return result;
  }).finally(() => {
    metadataWorkerInFlight.delete(cacheKey);
  });
}

// Helper function to read string from DataView
function getStringFromView(view: DataView, offset: number, length: number): string {
  let str = '';
  for (let i = 0; i < length; i++) {
    const char = view.getUint8(offset + i);
    if (char > 0) {
      str += String.fromCharCode(char);
    }
  }
  return str;
}

// Decode synchsafe integer (7 bits per byte, used in ID3v2)
function decodeSynchsafe(value: number): number {
  return ((value >> 24) & 0x7F) << 21 |
         ((value >> 16) & 0x7F) << 14 |
         ((value >> 8) & 0x7F) << 7 |
         (value & 0x7F);
}

// Decode text frame with proper encoding handling
function decodeTextFrame(buffer: ArrayBuffer): string {
  const view = new DataView(buffer);
  const encoding = view.getUint8(0);
  const data = buffer.slice(1);

  let text = '';
  try {
    if (encoding === 0 || encoding === 3) {
      // ISO-8859-1 or UTF-8
      text = new TextDecoder(encoding === 3 ? 'utf-8' : 'iso-8859-1').decode(data);
    } else if (encoding === 1 || encoding === 2) {
      // UTF-16 with BOM
      text = new TextDecoder('utf-16').decode(data);
    }
  } catch (e) {
    logger.error('Error decoding text frame:', e);
  }

  // Remove null characters, BOM, and trim
  return text
    .replace(/\0/g, '')
    .replace(/\uFEFF/g, '')
    .replace(/\uFFFF/g, '')
    .trim();
}

type WordLyricTags = Partial<Record<'QRC' | 'YRC', string>>;

function applyWordLyricTags(result: Partial<ParsedMetadata>, tags: WordLyricTags): void {
  for (const field of ['QRC', 'YRC'] as const) {
    const value = tags[field];
    if (!value) continue;
    try {
      const parsed = parseLyrics('', value, field === 'QRC' ? 'qrc' : 'yrc');
      if (!parsed.syncedLyrics?.some(line => line.words?.length)) continue;
      result.lyrics = parsed.plainText;
      result.syncedLyrics = parsed.syncedLyrics;
      return;
    } catch (error) {
      logger.warn('[MetadataService] Invalid embedded word lyrics:', field, error);
    }
  }
}

function readId3WordLyricTag(buffer: ArrayBuffer, tags: WordLyricTags): void {
  const encoding = new Uint8Array(buffer, 0, 1)[0];
  const charset = ['iso-8859-1', 'utf-16', 'utf-16be', 'utf-8'][encoding ?? -1];
  if (!charset) return;
  const [description, value] = new TextDecoder(charset).decode(buffer.slice(1)).split('\0');
  const field = description?.trim().toUpperCase();
  if (field === 'QRC' || field === 'YRC') {
    const text = value?.replace(/^\uFEFF/, '').trim();
    if (text) tags[field] = text;
  }
}

// Parse USLT (Unsynchronized Lyrics) frame
// Structure: <text encoding> $xx <language> $xx xx xx <content descriptor> <text>
function parseUSLTFrame(buffer: ArrayBuffer): string {
  const view = new DataView(buffer);
  let offset = 0;

  try {
    // 1 byte: text encoding
    const encoding = view.getUint8(offset);
    offset += 1;

    // 3 bytes: language (e.g., "eng")
    offset += 3;

    // Skip content descriptor (null terminated string)
    while (offset < buffer.byteLength) {
      if (encoding === 0 || encoding === 3) {
        // ISO-8859-1 or UTF-8 (1 byte per char)
        if (view.getUint8(offset) === 0) {
          offset += 1;
          break;
        }
        offset += 1;
      } else {
        // UTF-16 (2 bytes per char)
        if (view.getUint16(offset, false) === 0) {
          offset += 2;
          break;
        }
        offset += 2;
      }
    }

    // The rest is the lyrics text
    const textData = buffer.slice(offset);
    
    let text = '';
    if (encoding === 0 || encoding === 3) {
      text = new TextDecoder(encoding === 3 ? 'utf-8' : 'iso-8859-1').decode(textData);
    } else if (encoding === 1 || encoding === 2) {
      text = new TextDecoder('utf-16').decode(textData);
    }

    return text
      .replace(/\0/g, '')
      .replace(/\uFEFF/g, '')
      .replace(/\uFFFF/g, '')
      .trim();
  } catch (e) {
    logger.error('Error parsing USLT frame:', e);
    return '';
  }
}

// Decode picture (APIC) frame
function decodePictureFrame(buffer: ArrayBuffer): { coverUrl: string; imageDataOffset: number } {
  const view = new DataView(buffer);
  let offset = 0;

  try {
    // Read encoding byte
    const encoding = view.getUint8(offset);
    offset += 1;

    // Read MIME type (null terminated string)
    let mimeTypeEnd = offset;
    while (mimeTypeEnd < buffer.byteLength && view.getUint8(mimeTypeEnd) !== 0) {
      mimeTypeEnd++;
    }
    const mimeType = getStringFromView(view, offset, mimeTypeEnd - offset);
    offset = mimeTypeEnd + 1;

    // Skip picture type (1 byte)
    offset += 1;

    // Skip description (null terminated string with encoding)
    while (offset < buffer.byteLength) {
      if (encoding === 0 || encoding === 3) {
        if (view.getUint8(offset) === 0) {
          offset += 1;
          break;
        }
        offset += 1;
      } else {
        if (view.getUint16(offset, false) === 0) {
          offset += 2;
          break;
        }
        offset += 2;
      }
    }

    const imageData = buffer.slice(offset);
    const blob = new Blob([imageData], { type: mimeType || 'image/jpeg' });
    return { coverUrl: URL.createObjectURL(blob), imageDataOffset: offset };
  } catch (e) {
    logger.error('Error in decodePictureFrame:', e);
    return { coverUrl: '', imageDataOffset: 0 };
  }
}

// Simple ID3v2 parser for MP3 files
function parseID3v2(buffer: ArrayBuffer, ctx?: BufferParseContext, fileSize?: number): Partial<ParsedMetadata> {
  const view = new DataView(buffer);
  const result: Partial<ParsedMetadata> = {};

  if (buffer.byteLength < 10) return result;
  const wordLyricTags: WordLyricTags = {};

  // Check for ID3v2 header
  const header = getStringFromView(view, 0, 3);
  if (header !== 'ID3') {
    return result;
  }

  const majorVersion = view.getUint8(3);
  const flags = view.getUint8(5);
  const size = decodeSynchsafe(view.getUint32(6));
  if (ctx && size + 10 > buffer.byteLength) ctx.id3TagEnd = size + 10;

  // Check for extended header (ID3v2.3 and ID3v2.4)
  let offset = 10;
  if (flags & 0x40) {
    // Extended header present, skip it
    if (buffer.byteLength < offset + 4) return result;
    const extSize = majorVersion === 4 
      ? decodeSynchsafe(view.getUint32(offset))
      : view.getUint32(offset);
    offset += majorVersion === 4 ? extSize : extSize + 4;
  }

  const end = Math.min(size + 10, buffer.byteLength);
  
  // ID3v2.3 uses non-synchsafe frame sizes, ID3v2.4 uses synchsafe
  const isV23 = majorVersion === 3;

  while (offset + 10 <= end) {
    // Read frame header
    const frameId = getStringFromView(view, offset, 4);

    // Check if we hit padding
    if (frameId === '') {
      break;
    }

    // Frame size encoding differs between ID3v2.3 and ID3v2.4
    const rawFrameSize = view.getUint32(offset + 4);
    const frameSize = isV23 ? rawFrameSize : decodeSynchsafe(rawFrameSize);

    if (frameSize === 0 || frameSize > buffer.byteLength) {
      break;
    }

    const frameAvailable = offset + 10 + frameSize <= end;
    const frameData = buffer.slice(offset + 10, Math.min(offset + 10 + frameSize, end));

    if (frameId === 'TXXX') {
      if (frameAvailable) readId3WordLyricTag(frameData, wordLyricTags);
    } else if (frameId.startsWith('T')) {
      const text = decodeTextFrame(frameData);
      if (text) {
        switch (frameId) {
          case 'TIT2':
            result.title = text;
            break;
          case 'TPE1':
            result.artist = text;
            break;
          case 'TALB':
            result.album = text;
            break;
          case 'TLEN': {
            const ms = parseInt(text, 10);
            if (!isNaN(ms) && ms > 0) {
              result.duration = ms / 1000;
            }
            break;
          }
        }
      }
    } else if (frameId === 'USLT') {
      const text = parseUSLTFrame(frameData);
      if (text) {
        const parsedLyrics = parseLRCLyrics(text);
        result.lyrics = parsedLyrics.plainText;
        result.syncedLyrics = parsedLyrics.syncedLyrics;
      }
    } else if (frameId === 'SYLT') {
      const syncedLyrics = parseSYLTFrame(frameData);
      if (syncedLyrics.length > 0) {
        result.syncedLyrics = syncedLyrics;
        result.lyrics = syncedLyrics.map(l => l.text).join('\n');
      }
    } else if (frameId === 'APIC') {
      if (frameAvailable) {
        const pic = decodePictureFrame(frameData);
        result.coverUrl = pic.coverUrl;
      } else if (ctx) {
        const coverFileOffset = offset + 10;
        ctx.coverNeededRange = {
          offset: coverFileOffset,
          length: frameSize,
        };
      }
    }

    if (frameAvailable) {
      offset += 10 + frameSize;
    } else {
      break;
    }
  }

  applyWordLyricTags(result, wordLyricTags);

  // If duration not found via TLEN frame, try Xing/Info header (VBR/CBR fallback)
  if (!result.duration && size > 0) {
    const xingDuration = parseXingDuration(buffer, size + 10, fileSize);
    if (xingDuration) {
      result.duration = xingDuration;
    }
  }

  return result;
}

/**
 * MPEG audio duration estimation via Xing/Info header, with bitrate-based fallback.
 *
 * Strategy:
 * 1. Xing/Info header → precise frame-count based duration
 * 2. Bitrate × fileSize → estimated duration for CBR files without Xing/Info
 *
 * @param buffer - Audio file header buffer (must contain the first MPEG frame)
 * @param audioOffset - Byte offset where the first MPEG frame starts (after ID3v2 tag)
 * @param fileSize - Total file size in bytes (for bitrate-based fallback)
 * @returns Duration in seconds, or undefined if estimation not possible
 */
function parseXingDuration(buffer: ArrayBuffer, audioOffset: number, fileSize?: number): number | undefined {
  const view = new DataView(buffer);

  if (audioOffset + 4 > buffer.byteLength) return undefined;

  // Search for MPEG sync word (0xFFF) starting from audioOffset
  let offset = audioOffset;
  while (offset + 4 <= buffer.byteLength) {
    if ((view.getUint16(offset, false) & 0xFFE0) === 0xFFE0) {
      break;
    }
    offset++;
  }
  if (offset + 4 > buffer.byteLength) return undefined;

  const header = view.getUint32(offset, false);
  const version = (header >> 19) & 0x03;     // 3=MPEG1, 2=MPEG2, 0=MPEG2.5
  const layer = (header >> 17) & 0x03;       // 1=Layer III, 2=Layer II, 3=Layer I
  const bitrateIndex = (header >> 12) & 0x0F;
  const sampleRateIndex = (header >> 10) & 0x03;
  const channelMode = (header >> 6) & 0x03;  // 3=mono, 0-2=stereo/joint/dual

  // Validate: version==1 and sampleRateIndex==3 are reserved
  if (version === 1 || sampleRateIndex === 3) return undefined;
  if (layer === 0) return undefined; // reserved

  // Samples per frame by version and layer
  // MPEG raw layer bits: 01=Layer III, 10=Layer II, 11=Layer I
  const SAMPLES_PER_FRAME: Record<number, Record<number, number>> = {
    3: { 1: 1152, 2: 1152, 3: 384 },  // MPEG 1
    2: { 1: 576,  2: 1152, 3: 384 },  // MPEG 2
    0: { 1: 576,  2: 1152, 3: 384 },  // MPEG 2.5
  };
  const samplesPerFrame = SAMPLES_PER_FRAME[version]?.[layer];
  if (!samplesPerFrame) return undefined;

  // Sample rate lookup: [version][sampleRateIndex]
  const SAMPLE_RATES: Record<number, number[]> = {
    3: [44100, 48000, 32000],
    2: [22050, 24000, 16000],
    0: [11025, 12000,  8000],
  };
  const sampleRate = SAMPLE_RATES[version]?.[sampleRateIndex];
  if (!sampleRate) return undefined;

  // Xing header offset within the first MPEG frame (side information area)
  // MPEG 1:  32 bytes into frame (mono) / 36 bytes (stereo)
  // MPEG 2/2.5: 17 bytes (mono) / 21 bytes (stereo)
  const xingOffset = offset + (version === 3
    ? (channelMode === 3 ? 32 : 36)
    : (channelMode === 3 ? 17 : 21));

  if (xingOffset + 8 <= buffer.byteLength) {
    const signature = getStringFromView(view, xingOffset, 4);
    if (signature === 'Xing' || signature === 'Info') {
      // Flags field (4 bytes): bit 0 = frames count present
      const flags = view.getUint32(xingOffset + 4, false);
      if (flags & 0x01) {
        const numFramesOffset = xingOffset + 8;
        if (numFramesOffset + 4 <= buffer.byteLength) {
          const numFrames = view.getUint32(numFramesOffset, false);
          if (numFrames > 0) {
            return numFrames * samplesPerFrame / sampleRate;
          }
        }
      }
    }
  }

  // Fallback: bitrate-based duration estimation for CBR files without Xing/Info
  if (fileSize && fileSize > audioOffset && bitrateIndex > 0) {
    const BITRATES: Record<number, Record<number, number[]>> = {
      // version → layer → [bitrate by index]
      3: { // MPEG 1
        1: [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320],   // Layer III
        2: [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384],   // Layer II
        3: [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448], // Layer I
      },
      2: { // MPEG 2
        1: [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],         // Layer III
        2: [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],         // Layer II
        3: [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],    // Layer I
      },
      0: { // MPEG 2.5
        1: [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],         // Layer III
        2: [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],         // Layer II
        3: [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],    // Layer I
      },
    };
    const bitrate = BITRATES[version]?.[layer]?.[bitrateIndex];
    if (bitrate && bitrate > 0) {
      const audioDataSize = fileSize - audioOffset;
      return audioDataSize * 8 / (bitrate * 1000);
    }
  }

  return undefined;
}

// Parse SYLT (Synchronized Lyrics/Text) frame
function parseSYLTFrame(buffer: ArrayBuffer): { time: number; text: string }[] {
  const view = new DataView(buffer);
  const syncedLyrics: { time: number; text: string }[] = [];

  try {
    let offset = 0;
    const encoding = view.getUint8(offset);
    offset += 1;

    // Language (3 bytes)
    offset += 3;

    // Time stamp format (1 byte)
    const timeStampFormat = view.getUint8(offset);
    offset += 1;

    // Content type (1 byte)
    offset += 1;

    // Content descriptor (null terminated string)
    while (offset < buffer.byteLength) {
      if (encoding === 0 || encoding === 3) {
        if (view.getUint8(offset) === 0) {
          offset += 1;
          break;
        }
      } else {
        if (view.getUint16(offset, false) === 0) {
          offset += 2;
          break;
        }
      }
      offset += (encoding === 0 || encoding === 3) ? 1 : 2;
    }

    // Parse synchronized text entries
    while (offset + 4 <= buffer.byteLength) {
      // Read text until null terminator
      let text = '';
      while (offset < buffer.byteLength) {
        if (encoding === 0 || encoding === 3) {
          const byte = view.getUint8(offset);
          if (byte === 0) {
            offset += 1;
            break;
          }
          text += String.fromCharCode(byte);
          offset += 1;
        } else {
          const char = view.getUint16(offset, false);
          if (char === 0) {
            offset += 2;
            break;
          }
          text += String.fromCharCode(char);
          offset += 2;
        }
      }

      // Read time stamp (4 bytes)
      if (offset + 4 <= buffer.byteLength) {
        const timeStamp = view.getUint32(offset, false);
        offset += 4;

        // Convert time stamp to seconds based on format
        let timeInSeconds: number;
        if (timeStampFormat === 1) {
          // MPEG frames
          timeInSeconds = timeStamp / 1000; // Approximate
        } else if (timeStampFormat === 2) {
          // Milliseconds
          timeInSeconds = timeStamp / 1000;
        } else {
          // Default to milliseconds
          timeInSeconds = timeStamp / 1000;
        }

        if (text.trim()) {
          syncedLyrics.push({
            time: timeInSeconds,
            text: text.trim()
          });
        }
      }
    }

    return syncedLyrics;
  } catch (e) {
    logger.error('Error parsing SYLT frame:', e);
    return [];
  }
}

// MP4/M4A metadata parser (simplified)
function parseMP4(_buffer: ArrayBuffer): Partial<ParsedMetadata> {
  const result: Partial<ParsedMetadata> = {};
  // MP4 parsing is complex, would need full atom parsing
  // For now, return empty to fall back to defaults
  return result;
}

// FLAC metadata parser with full VORBIS_COMMENT and PICTURE support
function parseFLAC(buffer: ArrayBuffer, ctx?: BufferParseContext): Partial<ParsedMetadata> {
  const result: Partial<ParsedMetadata> = {};

  const view = new DataView(buffer);

  // Check for FLAC signature
  const signature = getStringFromView(view, 0, 4);
  if (signature !== 'fLaC') {
    return result;
  }

  let offset = 4; // Skip signature
  let hasVorbisComment = false;

  // Parse metadata blocks
  while (offset < buffer.byteLength - 4) {
    const header = view.getUint8(offset);
    const isLast = (header & 0x80) !== 0;
    const blockType = header & 0x7F;

    // Block size is 3 bytes (big endian)
    const blockSize = (view.getUint8(offset + 1) << 16) |
                     (view.getUint8(offset + 2) << 8) |
                     (view.getUint8(offset + 3));

    offset += 4; // Skip block header

    const blockData = buffer.slice(offset, Math.min(offset + blockSize, buffer.byteLength));
    const blockTruncated = offset + blockSize > buffer.byteLength;

    if (blockType === 0) {
      // STREAMINFO block (34 bytes)
      if (blockData.byteLength >= 18) {
        const blockView = new DataView(blockData);
        const sampleRate = (blockView.getUint16(10, false) << 4) |
                           ((blockView.getUint8(12) >> 4) & 0x0F);
        const totalSamplesHigh = blockView.getUint8(13) & 0x0F;
        const totalSamplesLow = blockView.getUint32(14, false);
        const totalSamples = totalSamplesHigh * 0x100000000 + totalSamplesLow;
        if (sampleRate > 0 && totalSamples > 0) {
          result.duration = totalSamples / sampleRate;
        }
      }
    } else if (blockType === 4) {
      hasVorbisComment = true;
      if (blockTruncated && ctx) {
        ctx.vorbisCommentNeededRange = {
          offset: offset,
          length: blockSize,
        };
      } else {
        const comments = parseVorbisComment(blockData);
        Object.assign(result, comments);
      }
    } else if (blockType === 6) {
      if (!blockTruncated) {
        result.coverUrl = parseFLACPicture(blockData);
      } else if (ctx) {
        ctx.coverNeededRange = {
          offset,
          length: blockSize,
        };
      }
    }

    offset += blockSize;
    if (ctx && !hasVorbisComment && !isLast && offset + 4 > buffer.byteLength) {
      ctx.flacNextBlockOffset = offset;
    }

    if (isLast) break;
  }

  return result;
}

// Parse VORBIS_COMMENT block
export function parseVorbisComment(buffer: ArrayBuffer): Partial<ParsedMetadata> {
  const result: Partial<ParsedMetadata> = {};
  const wordLyricTags: WordLyricTags = {};
  const view = new DataView(buffer);
  let offset = 0;

  try {
    // Vendor string length (4 bytes, little endian)
    const vendorLength = view.getUint32(offset, true);
    offset += 4;

    // Skip vendor string
    offset += vendorLength;

    // Comment list length (4 bytes, little endian)
    const commentCount = view.getUint32(offset, true);
    offset += 4;

    // Parse each comment
    for (let i = 0; i < commentCount && offset < buffer.byteLength; i++) {
      // Comment length (4 bytes, little endian)
      const commentLength = view.getUint32(offset, true);
      offset += 4;

      // Comment string (UTF-8)
      const commentBytes = buffer.slice(offset, offset + commentLength);
      const comment = new TextDecoder('utf-8').decode(commentBytes);
      offset += commentLength;

      // Parse FIELD=value format
      const equalPos = comment.indexOf('=');
      if (equalPos > 0) {
        const field = comment.substring(0, equalPos).toUpperCase();
        const value = comment.substring(equalPos + 1);
        const hasLrcTimestamp = /\[\d{2}:\d{2}(?:\.\d{1,3})?\]/.test(value);

        // Map common Vorbis comment fields to our metadata
        switch (field) {
          case 'TITLE':
            result.title = value;
            break;
          case 'ARTIST':
            result.artist = value;
            break;
          case 'ALBUM':
            result.album = value;
            break;
          case 'QRC':
          case 'YRC':
            if (value.trim()) wordLyricTags[field] = value;
            break;
          case 'LYRICS':
          case 'UNSYNCEDLYRICS':
          case 'LYRIC':
          case 'SYNCEDLYRICS':
          case 'SYNCHRONIZEDLYRICS': {
            const parsedLyrics = parseLRCLyrics(value);
            result.lyrics = parsedLyrics.plainText;
            result.syncedLyrics = parsedLyrics.syncedLyrics;
            break;
          }
          case 'COMMENT':
          case 'DESCRIPTION':
            // ffmpeg may place lyrics in COMMENT/DESCRIPTION on some platforms.
            // Only treat them as lyrics when they clearly look like LRC.
            if (!result.lyrics && hasLrcTimestamp) {
              const parsedLyrics = parseLRCLyrics(value);
              result.lyrics = parsedLyrics.plainText;
              result.syncedLyrics = parsedLyrics.syncedLyrics;
            }
            break;
          case 'TRACKNUMBER':
          case 'TRACK':
            // Could be used for track number, but we don't store it
            break;
        }
      }
    }
  } catch (e) {
    logger.error('Error parsing VORBIS_COMMENT:', e);
  }

  applyWordLyricTags(result, wordLyricTags);
  return result;
}

// Parse FLAC PICTURE block
function parseFLACPicture(buffer: ArrayBuffer): string {
  const view = new DataView(buffer);
  let offset = 0;

  try {
    // Picture type (4 bytes, BIG endian)
    offset += 4;

    // MIME type length (4 bytes, BIG endian)
    const mimeTypeLength = view.getUint32(offset, false);
    offset += 4;

    // MIME type (UTF-8 string)
    const mimeTypeBytes = buffer.slice(offset, offset + mimeTypeLength);
    const mimeType = new TextDecoder('utf-8').decode(mimeTypeBytes);
    offset += mimeTypeLength;

    // Picture description length (4 bytes, BIG endian)
    const descriptionLength = view.getUint32(offset, false);
    offset += 4;

    // Skip description (UTF-8 string)
    offset += descriptionLength;

    // Width, height, color depth, color count (4 bytes each, BIG endian)
    offset += 16;

    // Picture data length (4 bytes, BIG endian)
    const pictureDataLength = view.getUint32(offset, false);
    offset += 4;

    // Picture data
    const pictureData = buffer.slice(offset, offset + pictureDataLength);

    if (pictureData.byteLength < pictureDataLength) {
      return '';
    }

    const blob = new Blob([pictureData], { type: mimeType || 'image/jpeg' });
    return URL.createObjectURL(blob);
  } catch (e) {
    logger.error('Error parsing FLAC picture:', e);
    return '';
  }
}

/**
 * Helper function to get audio duration without blocking
 * Uses a hidden audio element and waits for loadedmetadata event
 */
function getAudioDuration(file: File): Promise<number> {
  return new Promise((resolve) => {
    const audio = new Audio();
    const objectUrl = URL.createObjectURL(file);

    // Set a short timeout (2 seconds) to avoid hanging
    const timeout = setTimeout(() => {
      audio.removeAttribute('src');
      audio.load();
      URL.revokeObjectURL(objectUrl);
      logger.warn('[MetadataService] Duration fetch timeout for:', file.name);
      resolve(0); // Return 0 if timeout
    }, 2000);

    audio.addEventListener('loadedmetadata', () => {
      clearTimeout(timeout);
      const duration = audio.duration;
      audio.removeAttribute('src');
      audio.load();
      URL.revokeObjectURL(objectUrl);
      resolve(duration || 0);
    }, { once: true });

    audio.addEventListener('error', () => {
      clearTimeout(timeout);
      URL.revokeObjectURL(objectUrl);
      logger.warn('[MetadataService] Failed to load audio for duration:', file.name);
      resolve(0); // Return 0 on error
    }, { once: true });

    // Start loading
    audio.src = objectUrl;
  });
}

export function parseMetadataFromBuffer(buffer: ArrayBuffer, fileName: string, fileSize?: number): ParsedBufferMetadata {
  const ctx: BufferParseContext = { bufferOffset: 0 };
  const lowerName = fileName.toLowerCase();
  let result: Partial<ParsedMetadata> = {};
  if (lowerName.endsWith('.mp3')) {
    result = parseID3v2(buffer, ctx, fileSize);
  } else if (lowerName.endsWith('.m4a') || lowerName.endsWith('.mp4')) {
    result = parseMP4(buffer);
  } else if (lowerName.endsWith('.flac')) {
    result = parseFLAC(buffer, ctx);
  }
  return {
    ...result,
    ...(ctx.id3TagEnd ? { id3TagEnd: ctx.id3TagEnd } : {}),
    ...(ctx.flacNextBlockOffset ? { flacNextBlockOffset: ctx.flacNextBlockOffset } : {}),
    coverNeededRange: ctx.coverNeededRange, vorbisCommentNeededRange: ctx.vorbisCommentNeededRange,
  };
}

/** The cloud range readers support embedded QRC/YRC in these tag containers. */
export function supportsEmbeddedWordLyrics(fileName: string): boolean {
  return /\.(flac|mp3)$/i.test(fileName);
}

type RangeReader = (start: number, endInclusive: number) => Promise<ArrayBuffer | null>;

/** A tag container bigger than this is not re-read; its word lyrics stay unscanned. */
const MAX_LYRIC_TAG_BYTES = 2 * 1024 * 1024;
/** FLAC block headers inspected while looking for the Vorbis comment block. */
const FLAC_BLOCK_SCAN_LIMIT = 16;

/** Completes lyric tags that extend beyond the initial audio header range. */
export async function completeCloudLyricTags(
  parsed: ParsedBufferMetadata,
  buffer: ArrayBuffer,
  fileName: string,
  fileSize: number,
  readRange: RangeReader,
): Promise<ParsedBufferMetadata> {
  let result = parsed;
  /** True when a lyric tag exists but could not be read in full. */
  let incomplete = false;

  const tagEnd = parsed.id3TagEnd;
  if (tagEnd && (!fileSize || tagEnd <= fileSize)) {
    if (tagEnd > MAX_LYRIC_TAG_BYTES) {
      incomplete = true;
    } else {
      const tail = await readRange(buffer.byteLength, tagEnd - 1);
      if (tail && buffer.byteLength + tail.byteLength >= tagEnd) {
        const combined = new Uint8Array(buffer.byteLength + tail.byteLength);
        combined.set(new Uint8Array(buffer));
        combined.set(new Uint8Array(tail), buffer.byteLength);
        // The original parse can have an in-memory APIC cover before the truncated tag.
        if (result.coverUrl) URL.revokeObjectURL(result.coverUrl);
        result = parseMetadataFromBuffer(combined.buffer, fileName, fileSize);
      } else {
        incomplete = true;
      }
    }
  }

  let commentRange = result.vorbisCommentNeededRange;
  let offset = result.flacNextBlockOffset;
  let blockLimitReached = false;
  // FLAC tags can follow a large PICTURE block. Read block headers without
  // transferring their payload unless the block contains Vorbis comments.
  for (let count = 0; !commentRange && offset !== undefined; count++) {
    if (count === FLAC_BLOCK_SCAN_LIMIT) {
      blockLimitReached = true;
      break;
    }
    if (fileSize > 0 && offset + 4 > fileSize) break;
    const header = await readRange(offset, offset + 3);
    if (!header || header.byteLength < 4) {
      incomplete = true;
      break;
    }
    const block = new DataView(header).getUint32(0);
    const length = block & 0xffffff;
    if ((block >>> 24 & 0x7f) === 4) {
      commentRange = { offset: offset + 4, length };
    }
    offset = block >>> 31 ? undefined : offset + 4 + length;
  }
  if (commentRange && commentRange.length > 0) {
    const { offset: start, length } = commentRange;
    const comments = await readRange(start, start + length - 1);
    if (comments?.byteLength && comments.byteLength >= length) {
      result = { ...result, ...parseVorbisComment(comments) };
    } else {
      incomplete = true;
    }
  } else if (blockLimitReached) {
    // Gave up before the last block: the comment block may sit further along.
    incomplete = true;
  }

  return incomplete ? { ...result, lyricTagScanIncomplete: true } : result;
}

export function parseCoverFromRange(buffer: ArrayBuffer, fileName: string, _rangeOffset: number): string {
  const lowerName = fileName.toLowerCase();
  try {
    if (lowerName.endsWith('.flac')) {
      // buffer contains a FLAC PICTURE block (without the 4-byte block header)
      // rangeOffset points to the start of the block data (after header)
      return parseFLACPicture(buffer);
    } else if (lowerName.endsWith('.mp3')) {
      // buffer contains an ID3v2 APIC frame (without the 10-byte frame header)
      const pic = decodePictureFrame(buffer);
      return pic.coverUrl;
    }
  } catch (e) {
    logger.error('[MetadataService] parseCoverFromRange failed:', e);
  }
  return '';
}

export async function parseAudioFile(file: File): Promise<ParsedMetadata> {
  const audioUrl = URL.createObjectURL(file);
  // Default values
  const defaultResult: ParsedMetadata = {
    title: file.name.replace(/\.[^/.]+$/, ""),
    artist: 'Unknown Artist',
    album: 'Unknown Album',
    duration: 0,
    coverUrl: '',
    lyrics: '',
    audioUrl,
    file
  };

  try {
    let metadata: Partial<ParsedMetadata> = {};
    let coverUrl = defaultResult.coverUrl;
    let workerParsed = false;

    // Try parsing in Web Worker first
    try {
      const workerResult = await parseMetadataInWorker(file);
      if (workerResult) {
        workerParsed = true;
        metadata = {
          ...(workerResult.title != null && { title: workerResult.title }),
          ...(workerResult.artist != null && { artist: workerResult.artist }),
          ...(workerResult.album != null && { album: workerResult.album }),
          lyrics: workerResult.lyrics || '',
          ...(workerResult.syncedLyrics != null && { syncedLyrics: workerResult.syncedLyrics }),
        };

        if (workerResult.coverData) {
          const blob = new Blob([workerResult.coverData], { type: workerResult.coverMime || 'image/jpeg' });
          coverUrl = URL.createObjectURL(blob);
        }
      }
    } catch (error) {
      logger.warn('[MetadataService] Worker parse failed, falling back to main thread:', error);
    }

    // Fallback to main thread parsing if worker was unavailable
    if (!workerParsed) {
      const arrayBuffer = await file.arrayBuffer();
      const lowerName = file.name.toLowerCase();
      if (lowerName.endsWith('.mp3')) {
        metadata = parseID3v2(arrayBuffer);
      } else if (lowerName.endsWith('.m4a') || lowerName.endsWith('.mp4')) {
        metadata = parseMP4(arrayBuffer);
      } else if (lowerName.endsWith('.flac')) {
        metadata = parseFLAC(arrayBuffer);
      }

      if (metadata.coverUrl) {
        coverUrl = metadata.coverUrl;
      }
    }

    // Get duration in parallel (non-blocking, short timeout)
    // This is much faster than the old 5-second timeout approach
    const duration = await getAudioDuration(file);

    return {
      title: metadata.title || defaultResult.title,
      artist: metadata.artist || defaultResult.artist,
      album: metadata.album || defaultResult.album,
      duration: duration || 0,
      coverUrl,
      lyrics: metadata.lyrics || '',
      syncedLyrics: metadata.syncedLyrics,
      audioUrl,
      file
    };
  } catch (error) {
    logger.error("Metadata parsing error:", file.name, error);
    return defaultResult;
  }
}

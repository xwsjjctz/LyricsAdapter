import { execFile } from 'node:child_process';
import { mkdtempSync, rmSync, type Stats } from 'node:fs';
import { rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';
import { isAppleLossless } from './metadata/m4a';
import { logger } from '../logger';

const run = promisify(execFile);
const cache = new Map<string, string>();
const inFlight = new Map<string, Promise<string>>();
let directory: string | undefined;
let sequence = 0;

// Chromium can play AAC in MP4, but rejects Apple Lossless. Decode only on
// demand, retaining the original path for the library, tags and audio:// URL.
async function prepare(source: string): Promise<string> {
  if (!await isAppleLossless(source)) return source;
  directory ??= mkdtempSync(path.join(tmpdir(), 'lyricsadapter-audio-'));
  const output = path.join(directory, String(++sequence) + '.wav');
  const options = { timeout: 120_000, windowsHide: true };
  try {
    if (process.platform === 'darwin') {
      await run('/usr/bin/afconvert', ['-f', 'WAVE', '-d', 'LEI24', source, output], options);
    } else {
      await run('ffmpeg', [
        '-nostdin', '-v', 'error', '-protocol_whitelist', 'file', '-f', 'mov', '-i', source,
        '-map', '0:a:0', '-c:a', 'pcm_s24le', output,
      ], options);
    }
    return output;
  } catch (error) {
    await rm(output, { force: true }).catch(() => {});
    throw error;
  }
}

// Concurrent initial and seek requests must see the same bytes. Keep the
// current and previous track warm; never evict the original AAC file.
export function m4aPlaybackPath(source: string, stat: Stats): Promise<string> {
  const key = JSON.stringify([source, stat.size, stat.mtimeMs]);
  const existing = cache.get(key);
  if (existing) {
    cache.delete(key);
    cache.set(key, existing);
    return Promise.resolve(existing);
  }
  const running = inFlight.get(key);
  if (running) return running;
  const pending = prepare(source).then(result => {
    cache.set(key, result);
    if (cache.size > 2) {
      const oldest = cache.keys().next().value!;
      const file = cache.get(oldest)!;
      cache.delete(oldest);
      if (directory && path.dirname(file) === directory) {
        void rm(file, { force: true }).catch(error => logger.warn('[M4A] Cache eviction failed:', error));
      }
    }
    return result;
  }).finally(() => inFlight.delete(key));
  inFlight.set(key, pending);
  return pending;
}

export function clearM4APlaybackCache(): void {
  cache.clear();
  if (!directory) return;
  try {
    rmSync(directory, { recursive: true, force: true });
  } catch (error) {
    logger.warn('[M4A] Temporary audio cleanup failed:', error);
  }
  directory = undefined;
}

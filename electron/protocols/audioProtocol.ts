import { protocol, app } from 'electron';
import path from 'path';
import fs from 'fs';
import rangeParser from 'range-parser';
import { clearM4APlaybackCache, m4aPlaybackPath } from '../services/m4aPlayback';
import { logger } from '../logger';
import { nodeReadableToWeb } from '../utils/nodeReadableToWeb';
import { RENDERER_CORS_HEADERS } from './rendererOrigin';

const MIME_TYPES: Record<string, string> = {
  '.flac': 'audio/flac',
  '.mp3': 'audio/mpeg',
  '.m4a': 'audio/mp4',
  '.mp4': 'audio/mp4',
  '.wav': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.aac': 'audio/aac',
  '.wma': 'audio/x-ms-wma',
};

/**
 * Parse Range header value.
 * 委托给 range-parser：支持 `bytes=start-end`、`bytes=start-`、`bytes=-suffix`
 * 等标准形式，返回首个区间或 null（语法非法 / 范围不可满足均视为无有效区间）。
 */
function parseRangeHeader(rangeHeader: string, fileSize: number): { start: number; end: number } | null {
  const parsed = rangeParser(fileSize, rangeHeader);
  // range-parser 返回 -1（不可满足）或 -2（语法非法）时均无有效区间
  if (typeof parsed === 'number' || parsed.length === 0) return null;
  const first = parsed[0]!;
  return { start: first.start, end: first.end };
}

/**
 * Register the `audio://` custom protocol for streaming local audio files.
 *
 * The browser's `<audio>` element will issue Range requests for seeking.
 * This handler returns proper 206 Partial Content responses with streaming
 * via `fs.createReadStream`, avoiding loading entire files into memory.
 *
 * URL format: audio://<encoded-file-path>
 */
export function registerAudioProtocol(): void {
  app.once('will-quit', clearM4APlaybackCache);
  app.whenReady().then(() => {
    protocol.handle('audio', async (request) => {
      try {
        // The player loads local files in CORS mode so the now-playing visuals
        // can analyse them; answer a preflight should Chromium send one.
        if (request.method === 'OPTIONS') {
          return new Response(null, { status: 204, headers: RENDERER_CORS_HEADERS });
        }

        // Parse URL to extract path: audio://localhost/absolute/path
        const parsedUrl = new URL(request.url);
        let decodedPath = decodeURIComponent(parsedUrl.pathname);

        // On Windows, URL pathname starts with / before the drive letter:
        //   audio://localhost/C:/Users/... → pathname = "/C:/Users/..."
        // path.resolve("/C:/Users/...") would treat the leading / as
        // "root of current drive", producing C:\C:\Users\... (double drive).
        // Strip the leading / so path.resolve produces C:\Users\...
        if (process.platform === 'win32') {
          decodedPath = decodedPath.replace(/^\/([a-zA-Z]:)/, '$1');
        }

        const resolvedPath = path.resolve(decodedPath);

        // Path traversal protection: ensure resolved path is an actual file
        if (!fs.existsSync(resolvedPath)) {
          logger.warn(`[AudioProtocol] File not found: ${resolvedPath}`);
          return new Response('File Not Found', { status: 404 });
        }

        const stat = fs.statSync(resolvedPath);
        if (!stat.isFile()) {
          return new Response('Forbidden', { status: 403 });
        }

        const playbackPath = path.extname(resolvedPath).toLowerCase() === '.m4a'
          ? await m4aPlaybackPath(resolvedPath, stat)
          : resolvedPath;
        const ext = path.extname(playbackPath).toLowerCase();
        const contentType = MIME_TYPES[ext] || 'application/octet-stream';
        const fileSize = playbackPath === resolvedPath ? stat.size : (await fs.promises.stat(playbackPath)).size;
        const rangeHeader = request.headers.get('range');

        // Debug: log Range requests to verify streaming is working
        if (rangeHeader) {
          logger.debug(`[AudioProtocol] Range: ${rangeHeader} (${path.basename(resolvedPath)})`);
        } else {
          logger.debug(`[AudioProtocol] Full request: ${path.basename(resolvedPath)} (${(fileSize / 1024 / 1024).toFixed(1)}MB)`);
        }

        // Handle Range request (for seeking/timeline scrubbing)
        if (rangeHeader) {
          const range = parseRangeHeader(rangeHeader, fileSize);
          if (!range) {
            return new Response('Requested Range Not Satisfiable', {
              status: 416,
              headers: {
                ...RENDERER_CORS_HEADERS,
                'Content-Range': `bytes */${fileSize}`,
                'Accept-Ranges': 'bytes',
              },
            });
          }

          const { start, end } = range;
          const chunkSize = end - start + 1;

          const stream = fs.createReadStream(playbackPath, {
            start,
            end,
            highWaterMark: 256 * 1024,
          });

          return new Response(nodeReadableToWeb(stream, request.signal), {
            status: 206,
            headers: {
              ...RENDERER_CORS_HEADERS,
              'Content-Type': contentType,
              'Content-Range': `bytes ${start}-${end}/${fileSize}`,
              'Content-Length': String(chunkSize),
              'Accept-Ranges': 'bytes',
            },
          });
        }

        // No valid Range header → return full file as stream
        const stream = fs.createReadStream(playbackPath, {
          highWaterMark: 256 * 1024,
        });

        return new Response(nodeReadableToWeb(stream, request.signal), {
          status: 200,
          headers: {
            ...RENDERER_CORS_HEADERS,
            'Content-Type': contentType,
            'Content-Length': String(fileSize),
            'Accept-Ranges': 'bytes',
          },
        });
      } catch (error) {
        logger.error('[AudioProtocol] Request error:', error);
        return new Response('Internal Server Error', { status: 500 });
      }
    });

    logger.info('[AudioProtocol] ✓ audio:// protocol registered');
  });
}

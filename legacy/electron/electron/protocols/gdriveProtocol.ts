import { app, protocol } from 'electron';
import { logger } from '../logger';
import { isValidGDriveFileId } from '../../src/shared/gdrive';
import { GDriveAuthError } from '../services/gdriveAuth';
import { gdriveClient, isAbortError } from '../services/gdriveClient';

/**
 * `gdrive://` custom protocol — proxies Google Drive audio streams through the
 * main process with Bearer authentication, single-flight 401 token refresh,
 * Range forwarding, and AbortSignal cancellation.
 *
 * URL format: gdrive://file/<fileId>
 */

const CORS_HEADERS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
  'Access-Control-Allow-Headers': 'Range, Content-Type',
  'Access-Control-Expose-Headers': 'Content-Range, Content-Length, Accept-Ranges',
};

function parseGDriveFileIdFromUrl(rawUrl: string): string | null {
  let parsedUrl: URL;
  try {
    parsedUrl = new URL(rawUrl);
  } catch {
    return null;
  }

  if (parsedUrl.protocol !== 'gdrive:' || parsedUrl.hostname !== 'file') {
    return null;
  }

  // Strip exactly one leading slash and reject nested path segments or traversal.
  const rawSegment = parsedUrl.pathname.replace(/^\/+/, '');
  if (!rawSegment || rawSegment.includes('/')) {
    return null;
  }

  let decoded: string;
  try {
    decoded = decodeURIComponent(rawSegment);
  } catch {
    return null;
  }

  return isValidGDriveFileId(decoded) ? decoded : null;
}

export function registerGDriveProtocol(): void {
  app.whenReady().then(() => {
    protocol.handle('gdrive', async (request) => {
      try {
        if (request.method === 'OPTIONS') {
          return new Response(null, { status: 204, headers: CORS_HEADERS });
        }

        if (request.method !== 'GET' && request.method !== 'HEAD') {
          return new Response('Method Not Allowed', { status: 405, headers: CORS_HEADERS });
        }

        const fileId = parseGDriveFileIdFromUrl(request.url);
        if (!fileId) {
          return new Response('Invalid Google Drive URL', { status: 400, headers: CORS_HEADERS });
        }

        const rangeHeader = request.headers.get('range');
        const upstream = await gdriveClient.fetchMediaStream(fileId, {
          method: request.method,
          range: rangeHeader,
          signal: request.signal,
        });

        if (!upstream.ok && upstream.status !== 206) {
          await upstream.body?.cancel().catch(() => {});
          const contentRange = upstream.headers.get('content-range');
          const errHeaders: Record<string, string> = { ...CORS_HEADERS };
          if (contentRange) errHeaders['Content-Range'] = contentRange;
          return new Response(`Google Drive upstream error: ${upstream.status}`, {
            status: upstream.status,
            headers: errHeaders,
          });
        }

        const contentType = upstream.headers.get('content-type') || 'application/octet-stream';
        const contentLength = upstream.headers.get('content-length');
        const contentRange = upstream.headers.get('content-range');

        const responseHeaders: Record<string, string> = {
          ...CORS_HEADERS,
          'Content-Type': contentType,
          'Accept-Ranges': 'bytes',
          'Cache-Control': 'private, no-store',
        };
        if (contentLength) responseHeaders['Content-Length'] = contentLength;
        if (contentRange) responseHeaders['Content-Range'] = contentRange;

        return new Response(request.method === 'HEAD' ? null : upstream.body, {
          status: upstream.status === 206 ? 206 : 200,
          headers: responseHeaders,
        });
      } catch (error) {
        if (request.signal.aborted || isAbortError(error)) {
          return new Response(null, { status: 499 });
        }

        if (error instanceof GDriveAuthError) {
          logger.warn('[GDriveProtocol] Auth error:', error.code);
          return new Response(error.message, { status: 401, headers: CORS_HEADERS });
        }

        const message = error instanceof Error ? error.message : 'Internal Server Error';
        logger.error('[GDriveProtocol] Stream error:', message);
        return new Response(message, { status: 502, headers: CORS_HEADERS });
      }
    });

    logger.info('[GDriveProtocol] ✓ gdrive:// protocol registered');
  });
}

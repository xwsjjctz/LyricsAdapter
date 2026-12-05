import fs from "fs";
import path from "path";
import { createHash } from "crypto";
import { app } from "electron";
import { logger } from "../logger";
import { sanitizeTrackId, coverExtFromMime } from "../utils/fileUtils";
import { computeWebdavCoverId, computeGDriveCoverId } from "../utils/webdavCoverId";
import {
  invalidateCoverThumbnails,
  invalidateCoverThumbnailsAsync,
  pruneOrphanCoverThumbnails,
  writeFileAtomicallyAsync,
} from "../protocols/coverProtocol";
import { handleIpc } from './ipcMainTyped';
import { fail, ok } from './typedResult';
import { remoteCoverCache } from '../services/artwork';
export function registerCoverHandlers(): void {
  handleIpc('cover-cache:info', () => remoteCoverCache().info());
  handleIpc('cover-cache:clear', async () => {
    await remoteCoverCache().clear();
    return remoteCoverCache().info();
  });

  /**
   * Whether a stored cover file still exists. The renderer checks a track's
   * cached `cover://` id with this before re-reading the audio, so a cover that
   * an older cleanup removed is rebuilt instead of staying broken.
   */
  handleIpc('cover-exists', (_event, payload: { id: string }) => {
    try {
      const id = typeof payload?.id === 'string' ? payload.id.trim() : '';
      if (!id || !/^[a-zA-Z0-9_-]{1,160}$/.test(id)) return ok({ exists: false });
      const coverDir = path.join(app.getPath('userData'), 'covers');
      const exists = ['jpg', 'jpeg', 'png', 'webp']
        .some(ext => fs.existsSync(path.join(coverDir, `${id}.${ext}`)));
      return ok({ exists });
    } catch (error) {
      return fail((error as Error).message);
    }
  });

  handleIpc('save-cover-thumbnail', async (_event, payload: { id: string; data: string; mime: string }) => {
    try {
      if (!payload?.id || !payload?.data) {
        return { success: false, error: 'Missing cover data' };
      }

      const userDataPath = app.getPath('userData');
      const coverDir = path.join(userDataPath, 'covers');
      const safeId = sanitizeTrackId(payload.id);
      const ext = coverExtFromMime(payload.mime);

      await fs.promises.mkdir(coverDir, { recursive: true });

      const coverPath = path.join(coverDir, `${safeId}.${ext}`);
      const buffer = Buffer.from(payload.data, 'base64');
      if (buffer.length === 0) {
        return { success: false, error: 'Invalid cover data' };
      }

      // Invalidate first: a permission failure must leave the old source in
      // place instead of reporting failure after partially changing state.
      await invalidateCoverThumbnailsAsync(coverPath);
      await writeFileAtomicallyAsync(coverPath, buffer);

      const version = createHash('sha256').update(buffer).digest('hex').slice(0, 16);
      const coverUrl = `cover://${safeId}.${ext}?v=${version}`;
      return { success: true, filePath: coverPath, coverUrl };
    } catch (error) {
      logger.error('Failed to save cover thumbnail:', error);
      return { success: false, error: (error as Error).message };
    }
  });

  handleIpc('delete-cover-thumbnail', async (_event, trackId: string) => {
    try {
      if (!trackId) {
        return { success: false, error: 'Missing trackId' };
      }

      const userDataPath = app.getPath('userData');
      const coverDir = path.join(userDataPath, 'covers');
      const candidateIds = new Set<string>([sanitizeTrackId(trackId)]);
      const webdavCover = computeWebdavCoverId(trackId);
      if (webdavCover) candidateIds.add(webdavCover);
      const gdriveCover = computeGDriveCoverId(trackId);
      if (gdriveCover) candidateIds.add(gdriveCover);
      const exts = ['jpg', 'jpeg', 'png', 'webp'];
      let deleted = false;

      for (const safeId of candidateIds) {
        for (const ext of exts) {
          const coverPath = path.join(coverDir, `${safeId}.${ext}`);
          // Also remove stale derived files when the source has already gone.
          invalidateCoverThumbnails(coverPath);
          if (fs.existsSync(coverPath)) {
            fs.unlinkSync(coverPath);
            deleted = true;
          }
        }
      }

      if (fs.existsSync(coverDir)) {
        // Covers written by an older id scheme for the same Drive file still
        // name this track; remove them too so the cache keeps no dead images.
        if (trackId.startsWith('gdrive-')) {
          const suffix = `-${trackId.slice('gdrive-'.length).toLowerCase()}`;
          if (suffix.length > 1) {
            for (const entry of fs.readdirSync(coverDir, { withFileTypes: true })) {
              if (!entry.isFile() || !entry.name.toLowerCase().startsWith('gdrive-')) continue;
              const entryExt = path.extname(entry.name);
              if (!exts.includes(entryExt.slice(1).toLowerCase())) continue;
              const base = path.basename(entry.name, entryExt);
              if (!base.toLowerCase().endsWith(suffix)) continue;
              const stalePath = path.join(coverDir, entry.name);
              invalidateCoverThumbnails(stalePath);
              try {
                fs.unlinkSync(stalePath);
                deleted = true;
              } catch (error) {
                if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
              }
            }
          }
        }
        pruneOrphanCoverThumbnails(coverDir);
      }

      return { success: true, deleted };
    } catch (error) {
      logger.error('Failed to delete cover thumbnail:', error);
      return { success: false, error: (error as Error).message };
    }
  });
}

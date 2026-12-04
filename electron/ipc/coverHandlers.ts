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
import { remoteCoverCache } from '../services/artwork';
export function registerCoverHandlers(): void {
  handleIpc('cover-cache:info', () => remoteCoverCache().info());
  handleIpc('cover-cache:clear', async () => {
    await remoteCoverCache().clear();
    return remoteCoverCache().info();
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
        pruneOrphanCoverThumbnails(coverDir);
      }

      return { success: true, deleted };
    } catch (error) {
      logger.error('Failed to delete cover thumbnail:', error);
      return { success: false, error: (error as Error).message };
    }
  });
}

import type { CloudSourceId } from '../../shared/cloudSources';
import { getDesktopAPI } from '../desktopAdapter';
import { logger } from '../logger';
import { webdavClient } from '../webdav/webdavClient';

/**
 * Lightweight connectivity probes for the cloud providers.
 *
 * Each probe is one request (WebDAV: PROPFIND depth 0, Drive: one root folder
 * listing) so a health refresh stays cheap enough to run at startup, when the
 * cloud view opens, and after a failed sync.
 */

/** PROPFIND depth 0 against the saved WebDAV account. */
export async function probeWebdavConnection(): Promise<boolean> {
  if (!webdavClient.hasConfig()) return false;
  try {
    const result = await webdavClient.testConnection();
    return result.success;
  } catch (error) {
    logger.debug('[CloudSources] WebDAV probe failed:', error);
    return false;
  }
}

/**
 * One Drive API call: the status only says the account is signed in locally, so
 * listing the root is what actually proves the token and network still work.
 */
export async function probeDriveConnection(): Promise<boolean> {
  const api = getDesktopAPI();
  if (!api) return false;
  try {
    const status = await api.gdriveGetStatus();
    if (!status.configured || !status.authorized || !status.folderId) return false;
    await api.gdriveListFolders('root');
    return true;
  } catch (error) {
    logger.debug('[CloudSources] Drive probe failed:', error);
    return false;
  }
}

export function probeCloudSource(source: CloudSourceId): Promise<boolean> {
  return source === 'webdav' ? probeWebdavConnection() : probeDriveConnection();
}

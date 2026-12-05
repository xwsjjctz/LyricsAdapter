/**
 * Process-neutral types for the built-in cloud providers (WebDAV and Google
 * Drive) that share the cloud slot. Used by the renderer's source filter and by
 * the main-process native menu.
 */

/** A concrete cloud provider id. */
export type CloudSourceId = 'webdav' | 'gdrive';

export const CLOUD_SOURCE_IDS: readonly CloudSourceId[] = ['webdav', 'gdrive'];

export function isCloudSourceId(value: unknown): value is CloudSourceId {
  return value === 'webdav' || value === 'gdrive';
}

/** Per-provider readiness as published by the cloud-sources store. */
export interface CloudSourceReadiness {
  webdavConfigured: boolean;
  driveReady: boolean;
  /** At least one authoritative readiness read finished. */
  initialized: boolean;
}

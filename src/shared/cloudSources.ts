/**
 * Process-neutral types for the built-in cloud providers (WebDAV and Google
 * Drive) that share the cloud slot. Used by the renderer's source filter and by
 * the main-process native menu.
 */

/** Which rows of the shared cloud slot are shown. */
export type CloudSourceFilterValue = 'all' | 'gdrive' | 'webdav';

/** A concrete cloud provider id. */
export type CloudSourceId = 'webdav' | 'gdrive';

export const CLOUD_SOURCE_IDS: readonly CloudSourceId[] = ['webdav', 'gdrive'];

export function isCloudSourceId(value: unknown): value is CloudSourceId {
  return value === 'webdav' || value === 'gdrive';
}

export function isCloudSourceFilterValue(value: unknown): value is CloudSourceFilterValue {
  return value === 'all' || value === 'gdrive' || value === 'webdav';
}

/** Titles the renderer supplies so the native menu matches the app language. */
export interface CloudSourceMenuLabels {
  all: string;
  gdrive: string;
  webdav: string;
}

export interface CloudSourceMenuRequest {
  /** Trigger position in window content coordinates (CSS px). */
  x: number;
  y: number;
  current: CloudSourceFilterValue;
  labels: CloudSourceMenuLabels;
}

/** Per-provider readiness as published by the cloud-sources store. */
export interface CloudSourceReadiness {
  webdavConfigured: boolean;
  driveReady: boolean;
  /** At least one authoritative readiness read finished. */
  initialized: boolean;
}

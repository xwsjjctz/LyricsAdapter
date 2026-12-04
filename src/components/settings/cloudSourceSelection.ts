import type { CloudSourceId } from '@/shared/cloudSources';
import type { CloudSourceHealth } from '@/services/cloud/cloudSourceHealth';

/**
 * The cloud provider whose settings panel is shown. The keys are the stored
 * source ids, so 123Pan stays `webdav` everywhere below the UI.
 */
export type CloudSourceKey = CloudSourceId;

/** What the cloud panels need to know before one of them is picked. */
export interface CloudPanelReadiness {
  /** A 123Pan (WebDAV) account is stored. */
  webdavConfigured: boolean;
  /** Google Drive is signed in and a music folder is selected. */
  driveConfigured: boolean;
  /** The Drive panel exists: the browser build has no main process to hold tokens. */
  driveAvailable: boolean;
}

/**
 * Which provider's panel shows before anyone picks one: the only configured
 * provider, else 123Pan. A connect guide's request is a state change in the
 * caller (`picked` below), not a default, so it survives later status loads.
 */
export function pickCloudSource(readiness: CloudPanelReadiness): CloudSourceKey {
  if (!readiness.driveAvailable) return 'webdav';
  if (readiness.driveConfigured && !readiness.webdavConfigured) return 'gdrive';
  return 'webdav';
}

/**
 * The green check in the cloud source switcher, the same rule as on Android: a
 * provider earns it only once a connection is confirmed. `configured` alone is
 * not enough — an unprobed ('unknown') or failing source must not look ready
 * before it has been verified.
 */
export function isCloudProviderReady(configured: boolean, health: CloudSourceHealth): boolean {
  return configured && health.status === 'connected';
}

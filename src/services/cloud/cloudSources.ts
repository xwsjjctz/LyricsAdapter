import type { GDriveStatus } from '../../shared/gdrive';
import { getDesktopAPI } from '../desktopAdapter';
import { logger } from '../logger';
import { webdavClient } from '../webdav/webdavClient';

/**
 * Readiness of the built-in cloud providers (WebDAV and Google Drive).
 *
 * The cloud slot is shared by both, so the shell must never ask "is WebDAV
 * configured?" to decide whether the cloud view is usable. This tiny store is
 * the single renderer-side answer: it is published by the settings hooks after a
 * save/sign-in/disconnect and refreshed once at startup.
 */

export interface CloudSourceState {
  /** A WebDAV account is stored. */
  webdavConfigured: boolean;
  /** Existing file IDs can play without a selected sync folder. */
  driveAuthorized: boolean;
  /** Google Drive is signed in and a music folder is selected. */
  driveReady: boolean;
  /** At least one authoritative readiness read finished (avoids first-frame hiding). */
  initialized: boolean;
}

const INITIAL_STATE: CloudSourceState = {
  webdavConfigured: false,
  driveAuthorized: false,
  driveReady: false,
  initialized: false,
};

type CloudSourceListener = (state: CloudSourceState) => void;

class CloudSourcesService {
  private state: CloudSourceState = INITIAL_STATE;
  private readonly listeners = new Set<CloudSourceListener>();
  private driveRefresh: Promise<void> | null = null;

  getState(): CloudSourceState {
    return this.state;
  }

  subscribe(listener: CloudSourceListener): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  private publish(patch: Partial<CloudSourceState>): void {
    const next = { ...this.state, ...patch };
    if (next.webdavConfigured === this.state.webdavConfigured
      && next.driveAuthorized === this.state.driveAuthorized
      && next.driveReady === this.state.driveReady
      && next.initialized === this.state.initialized) return;
    this.state = next;
    for (const listener of this.listeners) listener(this.state);
  }

  /** Reads the stored WebDAV account (renderer-local settings, no I/O). */
  refreshWebdav(): void {
    this.publish({ webdavConfigured: webdavClient.hasConfig() });
  }

  /** Publishes Drive readiness from a status the caller already fetched. */
  publishDriveStatus(status: GDriveStatus | null): void {
    this.publish({
      driveAuthorized: Boolean(status?.authorized),
      driveReady: Boolean(status?.authorized && status.folderId),
      initialized: true,
    });
  }

  /** Asks the main process for the current Drive status (single flight). */
  refreshDrive(): Promise<void> {
    const api = getDesktopAPI();
    if (!api) {
      this.publish({ driveAuthorized: false, driveReady: false });
      return Promise.resolve();
    }
    if (this.driveRefresh) return this.driveRefresh;

    const run = (async () => {
      try {
        this.publishDriveStatus(await api.gdriveGetStatus());
      } catch (error) {
        logger.warn('[CloudSources] Drive status lookup failed:', error);
      }
    })();
    this.driveRefresh = run;
    // Clear the single-flight slot once the lookup settles.
    void run.then(
      () => { if (this.driveRefresh === run) this.driveRefresh = null; },
      () => { if (this.driveRefresh === run) this.driveRefresh = null; },
    );
    return run;
  }

  async refreshAll(): Promise<void> {
    this.refreshWebdav();
    await this.refreshDrive();
    this.publish({ initialized: true });
  }
}

export const cloudSources = new CloudSourcesService();

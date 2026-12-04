import { webdavClient } from '../services/webdav/webdavClient';

export interface CloudLoadProgress {
  loaded: number;
  total: number;
}

/**
 * Cloud-library ViewModel: the cloud sync surface the shell consumes.
 *
 * `useLibraryCloudSync` and `useGoogleDriveSync` run in the composition root and
 * own loading and writing the cloud slot (each provider rewrites only its own
 * rows); this object only exposes progress, the manual refresh intent and
 * whether a WebDAV account is configured.
 */
export interface CloudViewModel {
  /** Progress of the running cloud load (WebDAV or Drive), or null when idle. */
  loadProgress: CloudLoadProgress | null;
  /** Read at call time: settings can save an account between renders. */
  hasConfig(): boolean;
  /** Re-list the cloud providers and apply the result to the cloud slot. */
  refresh(): Promise<void>;
}

export interface CloudViewModelOptions {
  loadProgress: CloudLoadProgress | null;
  refresh: () => Promise<void>;
}

const hasConfig = () => webdavClient.hasConfig();

export function useCloudViewModel({ loadProgress, refresh }: CloudViewModelOptions): CloudViewModel {
  return { loadProgress, hasConfig, refresh };
}

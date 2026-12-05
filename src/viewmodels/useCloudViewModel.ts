import type { CloudSourceReadiness } from '../shared/cloudSources';

export interface CloudLoadProgress {
  loaded: number;
  total: number;
}

export type { CloudSourceReadiness };

/**
 * Cloud-library ViewModel: the cloud sync surface the shell consumes.
 *
 * `useLibraryCloudSync` and `useGoogleDriveSync` run in the composition root and
 * own loading and writing the cloud slot (each provider rewrites only its own
 * rows); this object only exposes progress, the manual refresh intent, per
 * provider readiness and whether the cloud view has anything to show.
 *
 * The cloud slot is shared by WebDAV and Google Drive, so the view must not be
 * gated on WebDAV alone: a ready Drive folder or cached cloud rows are enough.
 */
export interface CloudViewModel {
  /** Progress of the running cloud load (WebDAV or Drive), or null when idle. */
  loadProgress: CloudLoadProgress | null;
  /** True when entering/refreshing the cloud view makes sense. */
  hasAnySource: boolean;
  /** True when a provider is configured or ready (not merely cached rows). */
  hasConfiguredSource: boolean;
  /** Readiness of each provider, for the source menu and offline hiding. */
  sources: CloudSourceReadiness;
  /** Re-list the cloud providers and apply the result to the cloud slot. */
  refresh(): Promise<void>;
}

export interface CloudViewModelOptions {
  loadProgress: CloudLoadProgress | null;
  refresh: () => Promise<void>;
  /** A provider is ready: a WebDAV account or a Drive folder. */
  hasConfiguredSource: boolean;
  /** Rows already in the cloud slot keep the view usable while offline. */
  cloudTrackCount: number;
  sources: CloudSourceReadiness;
}

export function useCloudViewModel({
  loadProgress,
  refresh,
  hasConfiguredSource,
  cloudTrackCount,
  sources,
}: CloudViewModelOptions): CloudViewModel {
  return {
    loadProgress,
    refresh,
    hasConfiguredSource,
    hasAnySource: hasConfiguredSource || cloudTrackCount > 0,
    sources,
  };
}

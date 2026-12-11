import { useEffect, useState } from 'react';
import { cloudSources, type CloudSourceState } from '../services/cloud/cloudSources';

export interface CloudSourcesModel extends CloudSourceState {
  /** At least one provider is ready (WebDAV account or Drive folder). */
  hasConfiguredSource: boolean;
}

/**
 * Renderer view of the built-in cloud providers. Refreshes once on mount (a
 * Drive sign-in from a previous session only exists in the main process) and
 * then follows whatever the settings hooks publish.
 */
export function useCloudSources(): CloudSourcesModel {
  const [state, setState] = useState<CloudSourceState>(() => cloudSources.getState());

  useEffect(() => cloudSources.subscribe(setState), []);

  useEffect(() => {
    void cloudSources.refreshAll();
  }, []);

  return {
    ...state,
    hasConfiguredSource: state.webdavConfigured || state.driveReady,
  };
}

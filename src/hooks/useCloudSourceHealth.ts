import { useCallback, useEffect, useRef, useState } from 'react';
import type { SlotId } from '../types';
import { CLOUD_SOURCE_IDS, type CloudSourceId } from '../shared/cloudSources';
import { logger } from '../services/logger';
import { indexedDBStorage } from '../services/storage/indexedDBStorage';
import { metadataFolderService } from '../services/webdav/metadataFolderService';
import { webdavClient } from '../services/webdav/webdavClient';
import { gdriveSyncService } from '../services/gdrive/gdriveSyncService';
import { cloudSources } from '../services/cloud/cloudSources';
import {
  CLOUD_SOURCE_CACHE_TTL_MS,
  cloudSourceHealth,
  isCloudSourceCacheExpired,
  type CloudSourceHealthMap,
} from '../services/cloud/cloudSourceHealth';
import { probeCloudSource } from '../services/cloud/cloudSourceProbe';

/** A probe is one small request per provider; don't repeat it on every render. */
const PROBE_THROTTLE_MS = 30_000;
const CACHE_TTL_DAYS = Math.round(CLOUD_SOURCE_CACHE_TTL_MS / 86_400_000);

/** Subscribes the caller to the persisted cloud-source health. */
export function useCloudSourceHealthState(): CloudSourceHealthMap {
  const [state, setState] = useState<CloudSourceHealthMap>(() => cloudSourceHealth.getState());
  useEffect(() => cloudSourceHealth.subscribe(setState), []);
  return state;
}

interface UseCloudSourceHealthMonitorOptions {
  /** Library hydration finished; startup checks wait for it. */
  ready: boolean;
  /** View slot; entering the cloud view refreshes the probes. */
  dataSource: SlotId;
  /**
   * Removes one provider's cached rows through the cloud slot's writer. Called
   * only after that provider's local caches were dropped by the 3-day rule.
   */
  removeSourceTracks: (source: CloudSourceId) => void;
}

/**
 * Keeps cloud-source health current and enforces the 3-day cache rule.
 *
 * Triggers: app start (after hydration), first/next entry of the cloud view
 * (throttled), readiness changes (sign-in, sign-out, config saved/cleared), and
 * Drive sync outcomes. WebDAV sync outcomes are reported by the WebDAV hook.
 * When a provider has been unreachable for the TTL, only its local caches and
 * cached rows are dropped — remote files and saved configuration stay.
 */
export function useCloudSourceHealthMonitor({
  ready,
  dataSource,
  removeSourceTracks,
}: UseCloudSourceHealthMonitorOptions): void {
  const removeSourceTracksRef = useRef(removeSourceTracks);
  removeSourceTracksRef.current = removeSourceTracks;
  const lastProbeAtRef = useRef(0);
  const cleaningRef = useRef(new Set<CloudSourceId>());

  /** Drops local caches of providers past the TTL, then forgets the clock. */
  const sweepExpiredCaches = useCallback(async () => {
    const now = Date.now();
    for (const source of CLOUD_SOURCE_IDS) {
      if (cleaningRef.current.has(source)) continue;
      if (!isCloudSourceCacheExpired(cloudSourceHealth.get(source), now)) continue;

      cleaningRef.current.add(source);
      try {
        if (source === 'gdrive') {
          await gdriveSyncService.clearCache();
        } else {
          webdavClient.clearCdnCache();
          await indexedDBStorage.clearWebdavMetadata();
          await indexedDBStorage.clearFileListSnapshot();
          metadataFolderService.clearCache();
        }
        removeSourceTracksRef.current(source);
        cloudSourceHealth.markCacheCleared(source);
        logger.info(
          `[CloudSourceHealth] Cleared ${source} local cache after ${CACHE_TTL_DAYS} days without a connection`,
        );
      } catch (error) {
        logger.warn(`[CloudSourceHealth] Failed to clear ${source} local cache:`, error);
      } finally {
        cleaningRef.current.delete(source);
      }
    }
  }, []);

  const probe = useCallback(async (source: CloudSourceId) => {
    const reachable = await probeCloudSource(source);
    if (reachable) cloudSourceHealth.markConnected(source);
    else cloudSourceHealth.markUnreachable(source);
    await sweepExpiredCaches();
  }, [sweepExpiredCaches]);

  const probeConfiguredSources = useCallback(async () => {
    const now = Date.now();
    if (now - lastProbeAtRef.current < PROBE_THROTTLE_MS) return;
    lastProbeAtRef.current = now;
    const readiness = cloudSources.getState();
    const probes: Promise<void>[] = [];
    if (readiness.webdavConfigured) probes.push(probe('webdav'));
    if (readiness.driveReady) probes.push(probe('gdrive'));
    await Promise.all(probes);
  }, [probe]);

  // Startup: authoritative readiness first, then probe what is configured and
  // let the 3-day rule clean up anything that has been offline too long.
  useEffect(() => {
    if (!ready) return;
    let cancelled = false;
    void (async () => {
      await cloudSources.refreshAll();
      if (cancelled) return;
      const readiness = cloudSources.getState();
      for (const source of CLOUD_SOURCE_IDS) {
        const configured = source === 'webdav' ? readiness.webdavConfigured : readiness.driveReady;
        if (!configured) cloudSourceHealth.markUnavailable(source);
      }
      // Unconditional: when every provider is already disconnected there is no
      // probe to sweep afterwards, and stale caches past the TTL must still go.
      await sweepExpiredCaches();
      await probeConfiguredSources();
    })();
    return () => { cancelled = true; };
  }, [probeConfiguredSources, ready, sweepExpiredCaches]);

  // Opening the cloud view re-checks the providers (throttled).
  useEffect(() => {
    if (dataSource !== 'cloud') return;
    void probeConfiguredSources();
  }, [dataSource, probeConfiguredSources]);

  // Signing in/out or saving/clearing a configuration changes reachability.
  useEffect(() => {
    let previous = cloudSources.getState();
    return cloudSources.subscribe(state => {
      const before = previous;
      previous = state;
      if (!state.initialized) return;
      for (const source of CLOUD_SOURCE_IDS) {
        const wasReady = source === 'webdav' ? before.webdavConfigured : before.driveReady;
        const isReady = source === 'webdav' ? state.webdavConfigured : state.driveReady;
        if (wasReady === isReady) continue;
        if (isReady) {
          void probe(source);
        } else {
          cloudSourceHealth.markUnavailable(source);
          // Signing out / clearing the config starts (or continues) the outage
          // clock; sweep now so an already-expired cache is dropped without
          // waiting for the next probe.
          void sweepExpiredCaches();
        }
      }
    });
  }, [probe, sweepExpiredCaches]);

  // A successful Drive sync is proof of reachability; a failed one is classified
  // by a probe so local errors (e.g. a truncated scan) don't hide the library.
  useEffect(() => {
    let previous = gdriveSyncService.getState().status;
    return gdriveSyncService.subscribe(state => {
      if (state.status === previous) return;
      previous = state.status;
      if (state.status === 'done') {
        cloudSourceHealth.markConnected('gdrive');
        void sweepExpiredCaches();
      } else if (state.status === 'error') {
        void probe('gdrive');
      }
    });
  }, [probe, sweepExpiredCaches]);
}

import type { CloudSourceId, CloudSourceReadiness } from '../../shared/cloudSources';
import { CLOUD_SOURCE_IDS, isCloudSourceId, type CloudSourceFilterValue } from '../../shared/cloudSources';
import { logger } from '../logger';
import { appStorage } from '../storage/appStorage';

/**
 * Per-provider connectivity health for the cloud library, plus the 3-day rule
 * that drops a provider's *local* cache once it has been unreachable for too
 * long. Only status/timestamps are stored here — never credentials or tokens,
 * and cached tracks are the only thing ever removed (remote files are untouched).
 */

export type CloudSourceHealthStatus = 'unknown' | 'connected' | 'unreachable';

export interface CloudSourceHealth {
  status: CloudSourceHealthStatus;
  /** Last successful connectivity check or sync, in epoch ms. */
  lastConnectedAt: number | null;
  /** When the current unbroken unreachable streak began, in epoch ms. */
  unreachableSince: number | null;
}

export type CloudSourceHealthMap = Record<CloudSourceId, CloudSourceHealth>;

/** Local caches of a provider are dropped after three days without a connection. */
export const CLOUD_SOURCE_CACHE_TTL_MS = 3 * 24 * 60 * 60 * 1000;

/** Non-sensitive app setting key (no credentials, safe in plain storage). */
const CLOUD_SOURCE_HEALTH_SETTING_KEY = 'cloud-source-health';

export function createUnknownCloudSourceHealth(): CloudSourceHealth {
  return { status: 'unknown', lastConnectedAt: null, unreachableSince: null };
}

export function createUnknownCloudSourceHealthMap(): CloudSourceHealthMap {
  return {
    webdav: createUnknownCloudSourceHealth(),
    gdrive: createUnknownCloudSourceHealth(),
  };
}

/** A check or sync succeeded: the provider is reachable again. */
export function markCloudSourceConnected(_health: CloudSourceHealth, now: number): CloudSourceHealth {
  return { status: 'connected', lastConnectedAt: now, unreachableSince: null };
}

/**
 * A check or sync failed, or the provider was signed out / unconfigured.
 * The first failure of a streak owns `unreachableSince`; later ones keep it so
 * the 3-day window is measured from when the outage began.
 */
export function markCloudSourceUnreachable(health: CloudSourceHealth, now: number): CloudSourceHealth {
  if (health.status === 'unreachable' && health.unreachableSince !== null) return health;
  return {
    status: 'unreachable',
    lastConnectedAt: health.lastConnectedAt,
    unreachableSince: health.unreachableSince ?? now,
  };
}

/** The local cache was dropped: forget both timestamps so nothing repeats. */
export function markCloudSourceCacheCleared(): CloudSourceHealth {
  return createUnknownCloudSourceHealth();
}

/** Unreachable providers keep their rows out of the cloud view while offline. */
export function isCloudSourceHidden(health: CloudSourceHealth): boolean {
  return health.status === 'unreachable';
}

/**
 * True when the provider's local cache has outlived its usefulness:
 * either it has been unreachable for the whole TTL, or it has not connected
 * successfully for the whole TTL (covers a provider that was never re-checked).
 * A connected provider is never expired.
 */
export function isCloudSourceCacheExpired(health: CloudSourceHealth, now: number): boolean {
  if (health.status === 'connected') return false;
  if (health.unreachableSince !== null && now - health.unreachableSince >= CLOUD_SOURCE_CACHE_TTL_MS) {
    return true;
  }
  if (health.lastConnectedAt !== null && now - health.lastConnectedAt >= CLOUD_SOURCE_CACHE_TTL_MS) {
    return true;
  }
  return false;
}

function parseTimestamp(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : null;
}

function parseStatus(value: unknown): CloudSourceHealthStatus {
  return value === 'connected' || value === 'unreachable' ? value : 'unknown';
}

function parseHealth(value: unknown): CloudSourceHealth {
  if (!value || typeof value !== 'object') return createUnknownCloudSourceHealth();
  const record = value as Record<string, unknown>;
  const status = parseStatus(record['status']);
  return {
    status,
    lastConnectedAt: parseTimestamp(record['lastConnectedAt']),
    // A connected provider has no open outage by definition.
    unreachableSince: status === 'connected' ? null : parseTimestamp(record['unreachableSince']),
  };
}

/** Tolerant reader: corrupted or legacy values fall back to "unknown". */
export function parseCloudSourceHealth(raw: string | null | undefined): CloudSourceHealthMap {
  const result = createUnknownCloudSourceHealthMap();
  if (!raw) return result;
  try {
    const parsed = JSON.parse(raw) as unknown;
    if (!parsed || typeof parsed !== 'object') return result;
    const record = parsed as Record<string, unknown>;
    for (const source of CLOUD_SOURCE_IDS) {
      result[source] = parseHealth(record[source]);
    }
    return result;
  } catch {
    return result;
  }
}

export function serializeCloudSourceHealth(map: CloudSourceHealthMap): string {
  return JSON.stringify({
    webdav: map.webdav,
    gdrive: map.gdrive,
  });
}

/**
 * Providers whose cached rows must stay out of the cloud view: unreachable
 * ones, plus providers that are no longer configured (their leftover cache is
 * hidden too and falls under the same 3-day rule). Readiness is only trusted
 * once an authoritative read finished, so the first frame shows cached rows.
 */
export function getHiddenCloudSources(
  health: CloudSourceHealthMap,
  readiness: CloudSourceReadiness,
): Set<CloudSourceId> {
  const hidden = new Set<CloudSourceId>();
  for (const source of CLOUD_SOURCE_IDS) {
    const ready = source === 'webdav' ? readiness.webdavConfigured : readiness.driveReady;
    if (health[source].status === 'unreachable') hidden.add(source);
    else if (readiness.initialized && !ready) hidden.add(source);
  }
  return hidden;
}

/**
 * The cloud rows a user may see: rows of hidden providers are excluded first,
 * then the optional source filter narrows to one provider. Every user-facing
 * cloud number (header total, switcher badge, play-all/shuffle pool, header
 * artwork) must come from this list, never from the raw slot.
 */
export function selectVisibleCloudTracks<T extends { source?: string | undefined }>(
  tracks: readonly T[],
  options: { hiddenSources: ReadonlySet<CloudSourceId>; filter?: CloudSourceFilterValue | undefined },
): T[] {
  const filter = options.filter ?? 'all';
  return tracks.filter(track => {
    if (isCloudSourceId(track.source) && options.hiddenSources.has(track.source)) return false;
    return filter === 'all' || track.source === filter;
  });
}

type CloudSourceHealthListener = (state: CloudSourceHealthMap) => void;

/**
 * Persisted health store. Reads are synchronous (appStorage has an in-memory
 * cache), writes are fire-and-forget and never block a check.
 */
class CloudSourceHealthService {
  private state: CloudSourceHealthMap = createUnknownCloudSourceHealthMap();
  private loaded = false;
  private readonly listeners = new Set<CloudSourceHealthListener>();

  private ensureLoaded(): void {
    if (this.loaded) return;
    this.loaded = true;
    try {
      this.state = parseCloudSourceHealth(appStorage.getItem(CLOUD_SOURCE_HEALTH_SETTING_KEY));
    } catch (error) {
      logger.warn('[CloudSourceHealth] Failed to read stored health:', error);
    }
  }

  getState(): CloudSourceHealthMap {
    this.ensureLoaded();
    return this.state;
  }

  get(source: CloudSourceId): CloudSourceHealth {
    return this.getState()[source];
  }

  subscribe(listener: CloudSourceHealthListener): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  markConnected(source: CloudSourceId, now = Date.now()): void {
    this.update(source, health => markCloudSourceConnected(health, now));
  }

  markUnreachable(source: CloudSourceId, now = Date.now()): void {
    this.update(source, health => markCloudSourceUnreachable(health, now));
  }

  /** Signed out or configuration cleared: treat like an outage for the TTL. */
  markUnavailable(source: CloudSourceId, now = Date.now()): void {
    this.markUnreachable(source, now);
  }

  /** Called after the local cache was dropped so the TTL starts over cleanly. */
  markCacheCleared(source: CloudSourceId): void {
    this.update(source, () => markCloudSourceCacheCleared());
  }

  private update(source: CloudSourceId, reduce: (health: CloudSourceHealth) => CloudSourceHealth): void {
    this.ensureLoaded();
    const previous = this.state[source];
    const next = reduce(previous);
    if (next === previous
      || (next.status === previous.status
        && next.lastConnectedAt === previous.lastConnectedAt
        && next.unreachableSince === previous.unreachableSince)) {
      return;
    }
    this.state = { ...this.state, [source]: next };
    this.persist();
    for (const listener of this.listeners) listener(this.state);
  }

  private persist(): void {
    try {
      void appStorage
        .setItem(CLOUD_SOURCE_HEALTH_SETTING_KEY, serializeCloudSourceHealth(this.state))
        .catch(error => logger.warn('[CloudSourceHealth] Failed to persist health:', error));
    } catch (error) {
      logger.warn('[CloudSourceHealth] Failed to persist health:', error);
    }
  }
}

export const cloudSourceHealth = new CloudSourceHealthService();

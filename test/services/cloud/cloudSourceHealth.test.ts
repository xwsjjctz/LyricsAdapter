import { describe, expect, it } from 'vitest';
import {
  CLOUD_SOURCE_CACHE_TTL_MS,
  createUnknownCloudSourceHealth,
  createUnknownCloudSourceHealthMap,
  getHiddenCloudSources,
  isCloudSourceCacheExpired,
  isCloudSourceHidden,
  markCloudSourceCacheCleared,
  markCloudSourceConnected,
  markCloudSourceUnreachable,
  parseCloudSourceHealth,
  selectVisibleCloudTracks,
  serializeCloudSourceHealth,
  type CloudSourceHealth,
  type CloudSourceHealthMap,
} from '@/services/cloud/cloudSourceHealth';

const DAY = 24 * 60 * 60 * 1000;
const HOUR = 60 * 60 * 1000;
const NOW = 1_700_000_000_000;

function health(overrides: Partial<CloudSourceHealth> = {}): CloudSourceHealth {
  return { ...createUnknownCloudSourceHealth(), ...overrides };
}

describe('cloudSourceHealth transitions', () => {
  it('marks a source connected and clears the outage streak', () => {
    const unreachable = health({ status: 'unreachable', unreachableSince: NOW - DAY, lastConnectedAt: NOW - 5 * DAY });

    expect(markCloudSourceConnected(unreachable, NOW)).toEqual({
      status: 'connected',
      lastConnectedAt: NOW,
      unreachableSince: null,
    });
  });

  it('records the first failure of a streak and keeps that start on later failures', () => {
    const first = markCloudSourceUnreachable(health({ status: 'connected', lastConnectedAt: NOW - DAY }), NOW);
    expect(first).toEqual({
      status: 'unreachable',
      lastConnectedAt: NOW - DAY,
      unreachableSince: NOW,
    });

    const later = markCloudSourceUnreachable(first, NOW + HOUR);
    expect(later.status).toBe('unreachable');
    expect(later.unreachableSince).toBe(NOW);
    expect(later.lastConnectedAt).toBe(NOW - DAY);
  });

  it('forgets both timestamps after the cache was cleared', () => {
    expect(markCloudSourceCacheCleared()).toEqual(createUnknownCloudSourceHealth());
  });

  it('hides only unreachable providers', () => {
    expect(isCloudSourceHidden(health({ status: 'unknown' }))).toBe(false);
    expect(isCloudSourceHidden(health({ status: 'connected', lastConnectedAt: NOW }))).toBe(false);
    expect(isCloudSourceHidden(health({ status: 'unreachable', unreachableSince: NOW }))).toBe(true);
  });
});

describe('isCloudSourceCacheExpired (3-day offline rule)', () => {
  it('never expires a connected provider, however old its timestamps are', () => {
    expect(isCloudSourceCacheExpired(
      health({ status: 'connected', lastConnectedAt: NOW - 10 * DAY, unreachableSince: null }),
      NOW,
    )).toBe(false);
  });

  it('keeps the cache during the first three days of an outage', () => {
    expect(isCloudSourceCacheExpired(
      health({ status: 'unreachable', unreachableSince: NOW - (3 * DAY - 1) }),
      NOW,
    )).toBe(false);
  });

  it('expires once the outage reaches the TTL', () => {
    expect(isCloudSourceCacheExpired(
      health({ status: 'unreachable', unreachableSince: NOW - 3 * DAY }),
      NOW,
    )).toBe(true);
    expect(isCloudSourceCacheExpired(
      health({ status: 'unreachable', unreachableSince: NOW - 4 * DAY }),
      NOW,
    )).toBe(true);
  });

  it('expires an unchecked provider whose last success is older than the TTL', () => {
    expect(isCloudSourceCacheExpired(
      health({ status: 'unknown', unreachableSince: null, lastConnectedAt: NOW - 3 * DAY }),
      NOW,
    )).toBe(true);
    // A failed check may carry an older success without the outage being that old.
    expect(isCloudSourceCacheExpired(
      health({ status: 'unreachable', unreachableSince: NOW - DAY, lastConnectedAt: NOW - 8 * DAY }),
      NOW,
    )).toBe(true);
  });

  it('does not expire a provider that has never connected', () => {
    expect(isCloudSourceCacheExpired(createUnknownCloudSourceHealth(), NOW)).toBe(false);
    expect(isCloudSourceCacheExpired(
      health({ status: 'unreachable', unreachableSince: NOW - HOUR, lastConnectedAt: null }),
      NOW,
    )).toBe(false);
  });

  it('uses a 3-day TTL by definition', () => {
    expect(CLOUD_SOURCE_CACHE_TTL_MS).toBe(3 * 24 * 60 * 60 * 1000);
  });
});

describe('getHiddenCloudSources (offline hiding)', () => {
  const readiness = { webdavConfigured: true, driveReady: true, initialized: true };
  const connected: CloudSourceHealthMap = {
    webdav: health({ status: 'connected', lastConnectedAt: NOW }),
    gdrive: health({ status: 'connected', lastConnectedAt: NOW }),
  };

  it('hides a provider that is unreachable', () => {
    const map: CloudSourceHealthMap = {
      ...connected,
      gdrive: health({ status: 'unreachable', unreachableSince: NOW - HOUR }),
    };

    expect([...getHiddenCloudSources(map, readiness)]).toEqual(['gdrive']);
  });

  it('hides a provider that is no longer configured once readiness is known', () => {
    expect([...getHiddenCloudSources(connected, { ...readiness, driveReady: false })]).toEqual(['gdrive']);
    expect([...getHiddenCloudSources(connected, { ...readiness, webdavConfigured: false })]).toEqual(['webdav']);
  });

  it('shows cached rows until readiness has been read at least once', () => {
    expect([...getHiddenCloudSources(connected, { webdavConfigured: false, driveReady: false, initialized: false })]).toEqual([]);
  });

  it('hides nothing when every provider is reachable and configured', () => {
    expect([...getHiddenCloudSources(connected, readiness)]).toEqual([]);
    expect([...getHiddenCloudSources(createUnknownCloudSourceHealthMap(), readiness)]).toEqual([]);
  });
});

describe('selectVisibleCloudTracks (cloud totals and rows)', () => {
  const readiness = { webdavConfigured: true, driveReady: true, initialized: true };
  const tracks = [
    ...Array.from({ length: 240 }, (_, index) => ({ id: `webdav-${index}`, source: 'webdav' as const })),
    { id: 'gdrive-1', source: 'gdrive' as const },
    { id: 'gdrive-2', source: 'gdrive' as const },
  ];
  const webdavUnreachable: CloudSourceHealthMap = {
    webdav: health({ status: 'unreachable', unreachableSince: NOW - DAY, lastConnectedAt: NOW - 4 * DAY }),
    gdrive: health({ status: 'connected', lastConnectedAt: NOW }),
  };

  it('drops the unreachable provider from the rows and from the count', () => {
    const hidden = getHiddenCloudSources(webdavUnreachable, readiness);
    const visible = selectVisibleCloudTracks(tracks, { hiddenSources: hidden });

    expect(visible.map(track => track.id)).toEqual(['gdrive-1', 'gdrive-2']);
    expect(visible).toHaveLength(2);
  });

  it('applies the source filter on top of the hidden set', () => {
    const hidden = getHiddenCloudSources(webdavUnreachable, readiness);

    expect(selectVisibleCloudTracks(tracks, { hiddenSources: hidden, filter: 'gdrive' })).toHaveLength(2);
    // Selecting the hidden provider yields nothing; the shell resets to "all".
    expect(selectVisibleCloudTracks(tracks, { hiddenSources: hidden, filter: 'webdav' })).toHaveLength(0);
  });

  it('keeps a provider whose cached rows are still visible', () => {
    const hidden = getHiddenCloudSources(webdavUnreachable, readiness);
    const all = selectVisibleCloudTracks(tracks, { hiddenSources: hidden, filter: 'all' });

    expect(all.some(track => track.source === 'webdav')).toBe(false);
    expect(all.filter(track => track.source === 'gdrive')).toHaveLength(2);
  });

  it('hides a provider that is no longer configured, leaving only visible rows', () => {
    const hidden = getHiddenCloudSources(createUnknownCloudSourceHealthMap(), { ...readiness, driveReady: false });
    const visible = selectVisibleCloudTracks(tracks, { hiddenSources: hidden });

    expect(visible.every(track => track.source === 'webdav')).toBe(true);
    expect(visible).toHaveLength(240);
  });

  it('returns an empty list when every provider is hidden', () => {
    const hidden = getHiddenCloudSources(webdavUnreachable, { ...readiness, driveReady: false });

    expect(selectVisibleCloudTracks(tracks, { hiddenSources: hidden })).toHaveLength(0);
  });
});

describe('cloudSourceHealth persistence', () => {
  it('round-trips both providers', () => {
    const value = {
      webdav: health({ status: 'connected' as const, lastConnectedAt: NOW }),
      gdrive: health({ status: 'unreachable' as const, unreachableSince: NOW - DAY }),
    };

    expect(parseCloudSourceHealth(serializeCloudSourceHealth(value))).toEqual(value);
  });

  it('falls back to unknown for empty or corrupted values', () => {
    const unknown = { webdav: createUnknownCloudSourceHealth(), gdrive: createUnknownCloudSourceHealth() };
    expect(parseCloudSourceHealth(null)).toEqual(unknown);
    expect(parseCloudSourceHealth('not json')).toEqual(unknown);
    expect(parseCloudSourceHealth('[]')).toEqual(unknown);
  });

  it('sanitizes partially invalid entries', () => {
    const parsed = parseCloudSourceHealth(JSON.stringify({
      webdav: { status: 'bogus', lastConnectedAt: 'yesterday', unreachableSince: -5 },
      gdrive: { status: 'connected', lastConnectedAt: NOW, unreachableSince: NOW },
    }));

    expect(parsed.webdav).toEqual({ status: 'unknown', lastConnectedAt: null, unreachableSince: null });
    expect(parsed.gdrive).toEqual({ status: 'connected', lastConnectedAt: NOW, unreachableSince: null });
  });
});

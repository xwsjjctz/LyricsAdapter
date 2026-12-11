import { useCallback } from 'react';
import { LibrarySlot, Track, SlotId, PlaybackContext } from '../types';
import { logger } from '../services/logger';
import { useStoreSelector } from '../stores/createStore';
import type { LibraryStateStore } from '../stores/libraryState';

/** LRU cap for the online-playback list (most-recent at the head). */
const ONLINE_MAX_TRACKS = 50;

interface SlotPersistenceData {
  currentTrackIndex: number;
  currentTime: number;
  volume: number;
  playbackMode: 'order' | 'shuffle' | 'repeat-one';
  scrollPosition: number;
  filterType: 'default' | 'album' | 'artist';
  categorySelection: string | null;
}

interface PersistedSlotState {
  localSlot?: SlotPersistenceData | Partial<SlotPersistenceData>;
  cloudSlot?: SlotPersistenceData | Partial<SlotPersistenceData>;
  onlineSlot?: SlotPersistenceData | Partial<SlotPersistenceData>;
  playlistSlot?: SlotPersistenceData | Partial<SlotPersistenceData>;
  activeSlotId?: SlotId;
  activeDataSource?: SlotId;
  localPlaybackContext?: PlaybackContext;
  cloudPlaybackContext?: PlaybackContext;
}

/**
 * 云端排序键：lastModified（PROPFIND 的 getlastmodified，即「上传时间」，存为 number 毫秒）。
 * 缺失/非法视为 0（最旧，置顶）。以单一确定性键排序，彻底消除上传版/扫描版 id 分裂导致的跳位。
 */
function cloudSortKey(t: Track): number {
  const v = t.lastModified;
  return typeof v === 'number' && Number.isFinite(v) ? v : 0;
}

/** 云端曲目按上传时间升序排序：最新上传的在列表最底部。 */
function sortCloudTracks(tracks: Track[]): Track[] {
  return [...tracks].sort((a, b) => cloudSortKey(a) - cloudSortKey(b));
}

/**
 * 排序后把 currentTrackIndex 重新指向原正在播放的曲目。
 * 按 id 匹配；webdav 额外按 fileName 兜底（上传版/扫描版 id 不同但同一文件）。
 * 找不到（已被删除）则置 -1。
 */
function reindexCurrent(cloud: LibrarySlot, newTracks: Track[]): number {
  const cur = cloud.currentTrackIndex;
  if (cur < 0 || cur >= cloud.tracks.length) return cur;
  const playing = cloud.tracks[cur]!;
  const idx = newTracks.findIndex(t =>
    t.id === playing.id ||
    (!!playing.fileName && t.source === 'webdav' && t.fileName === playing.fileName)
  );
  return idx >= 0 ? idx : -1;
}

/**
 * The single writer of slot state in the library store. Controllers receive
 * these operations; components only read the store through selectors.
 */
export function useLibrarySlots(store: LibraryStateStore) {
  const slots = useStoreSelector(store, state => state.slots);
  const activeSlotId = useStoreSelector(store, state => state.activeSlotId);

  const setSlots = useCallback((update: (previous: Record<SlotId, LibrarySlot>) => Record<SlotId, LibrarySlot>) => {
    store.setState(state => {
      const next = update(state.slots);
      return next === state.slots ? state : { ...state, slots: next };
    });
  }, [store]);

  const setActiveSlotId = useCallback((slotId: SlotId) => {
    store.setState(state => state.activeSlotId === slotId ? state : { ...state, activeSlotId: slotId });
  }, [store]);

  const activeSlot = slots[activeSlotId];
  const activeTracks = activeSlot.tracks;
  const activeTrackIndex = activeSlot.currentTrackIndex;

  const switchTo = useCallback((slotId: SlotId) => {
    setActiveSlotId(slotId);
  }, [setActiveSlotId]);

  // An updater that returns the same slot leaves the store (and subscribers) untouched.
  const updateSlot = useCallback((slotId: SlotId, updater: (slot: LibrarySlot) => LibrarySlot) => {
    setSlots(prev => {
      const next = updater(prev[slotId]);
      return next === prev[slotId] ? prev : { ...prev, [slotId]: next };
    });
  }, [setSlots]);

  const setActiveTrackIndex = useCallback((index: number | ((prev: number) => number)) => {
    setSlots(prev => {
      const slot = prev[activeSlotId];
      const newIndex = typeof index === 'function' ? index(slot.currentTrackIndex) : index;
      if (newIndex === slot.currentTrackIndex) return prev;
      return {
        ...prev,
        [activeSlotId]: { ...slot, currentTrackIndex: newIndex },
      };
    });
  }, [activeSlotId, setSlots]);

  const setActiveTracks = useCallback((updater: Track[] | ((prev: Track[]) => Track[])) => {
    setSlots(prev => {
      const slot = prev[activeSlotId];
      const newTracks = typeof updater === 'function' ? updater(slot.tracks) : updater;
      return {
        ...prev,
        [activeSlotId]: { ...slot, tracks: newTracks },
      };
    });
  }, [activeSlotId, setSlots]);

  const setActiveVolume = useCallback((volume: number) => {
    setSlots(prev => ({
      ...prev,
      [activeSlotId]: { ...prev[activeSlotId], volume },
    }));
  }, [activeSlotId, setSlots]);

  const setActivePlaybackMode = useCallback((mode: 'order' | 'shuffle' | 'repeat-one' | ((prev: 'order' | 'shuffle' | 'repeat-one') => 'order' | 'shuffle' | 'repeat-one')) => {
    setSlots(prev => {
      const slot = prev[activeSlotId];
      const newMode = typeof mode === 'function' ? mode(slot.playbackMode) : mode;
      return {
        ...prev,
        [activeSlotId]: { ...slot, playbackMode: newMode },
      };
    });
  }, [activeSlotId, setSlots]);

  const setActiveScrollPosition = useCallback((position: number) => {
    setSlots(prev => ({
      ...prev,
      [activeSlotId]: { ...prev[activeSlotId], scrollPosition: position },
    }));
  }, [activeSlotId, setSlots]);

  const setActiveFilterType = useCallback((filterType: 'default' | 'album' | 'artist') => {
    setSlots(prev => ({
      ...prev,
      [activeSlotId]: { ...prev[activeSlotId], filterType },
    }));
  }, [activeSlotId, setSlots]);

  const setActiveCategorySelection = useCallback((categorySelection: string | null) => {
    setSlots(prev => ({
      ...prev,
      [activeSlotId]: { ...prev[activeSlotId], categorySelection },
    }));
  }, [activeSlotId, setSlots]);

  const loadCloudTracks = useCallback((tracks: Track[]) => {
    setSlots(prev => {
      const cloud = prev.cloud;

      // The scan result is the WebDAV membership baseline. Rows owned by other
      // cloud providers in the same slot (Google Drive) are never added,
      // removed or replaced from a WebDAV scan.
      const incomingIds = new Set(tracks.map(t => t.id));
      const otherSources = cloud.tracks.filter(t => t.source !== 'webdav' && !incomingIds.has(t.id));
      const incomingNames = new Set(
        tracks.filter(t => t.source === 'webdav' && t.fileName).map(t => t.fileName!)
      );
      // incoming（扫描结果）是云端成员基准。prev 中被同 id 或同名扫描版覆盖的剔除；
      // 但保留 incoming 未命中的 prev 独有项（如刚上传、PROPFIND 尚未返回的竞态，避免被误删）。
      // incoming 为空（清缓存 / 服务器无文件）时直接清空 WebDAV 成员，不再保留 prev。
      const keptFromPrev = tracks.length > 0 ? cloud.tracks.filter(t => {
        if (t.source !== 'webdav') return false;
        if (incomingIds.has(t.id)) return false; // 同 id：用扫描版
        if (t.fileName && incomingNames.has(t.fileName)) return false; // 同名：用扫描版（兼容上传/扫描 id 分裂）
        return true; // incoming 没有 → prev 独有，保留
      }) : [];

      // 按上传时间（lastModified）升序排序：最新上传的在最底部。
      const sorted = sortCloudTracks([...tracks, ...keptFromPrev, ...otherSources]);

      return {
        ...prev,
        cloud: { ...cloud, tracks: sorted, currentTrackIndex: reindexCurrent(cloud, sorted) },
      };
    });
  }, [setSlots]);

  const mergeCloudTracks = useCallback((added: Track[], removedIds: string[], updated: Track[]) => {
    setSlots(prev => {
      const cloud = prev.cloud;
      const removedSet = new Set(removedIds);
      const updatedMap = new Map(updated.map(t => [t.id, t]));
      const currentPlayingId = cloud.currentTrackIndex >= 0 && cloud.currentTrackIndex < cloud.tracks.length
        ? cloud.tracks[cloud.currentTrackIndex]!.id
        : null;

      const filtered = cloud.tracks.filter(t => {
        // Rows from other cloud providers (Google Drive) keep their membership.
        if (t.source !== 'webdav') return true;
        if (!removedSet.has(t.id)) return true;
        if (t.id === currentPlayingId) return true;
        return false;
      }).map(t => {
        if (t.source !== 'webdav') return t;
        if (removedSet.has(t.id) && t.id === currentPlayingId) {
          return { ...t, available: false };
        }
        if (updatedMap.has(t.id)) {
          return updatedMap.get(t.id)!;
        }
        return t;
      });

      const existingIds = new Set(filtered.map(t => t.id));

      // webdav 同名去重（修复刷新重复追加）：
      // 上传构造的曲目 id = webdav-/<fileName>；扫描构造的 id = webdav-<PROPFIND path>。
      // 当服务器返回路径型 href（不含 host）时，path 含 baseSegment（如 /dav/Song.mp3），
      // 与上传用的 /<fileName> 不同 → 两条 id 不一致 → 精确去重失败 → 同一首被当新曲追加（重复）。
      // WebDAV 根目录文件名唯一，故按 fileName 把「扫描版」替换掉「上传版」，采用 canonical id/path/元数据，
      // 消除重复。顺序不再依赖此处（由下方 sortCloudTracks 按上传时间统一排序）。
      const webdavNameIndex = new Map<string, number>();
      filtered.forEach((t, i) => {
        if (t.source === 'webdav' && t.fileName) webdavNameIndex.set(t.fileName, i);
      });
      const replacements = new Map<number, Track>(); // filtered 下标 → 用以替换的扫描版
      const newAdded: Track[] = [];
      const seenIds = new Set(existingIds);
      for (const t of added) {
        if (seenIds.has(t.id)) continue; // 精确命中：已在列表
        const sameNameIdx = t.source === 'webdav' && t.fileName ? webdavNameIndex.get(t.fileName) : undefined;
        if (sameNameIdx !== undefined && !replacements.has(sameNameIdx)) {
          replacements.set(sameNameIdx, t); // 用扫描版取代上传版（去重）
          seenIds.add(t.id);
          continue;
        }
        newAdded.push(t);
      }
      const merged = filtered.map((t, i) => replacements.get(i) ?? t);

      // 按上传时间（lastModified）升序排序：最新上传的在最底部。
      const sorted = sortCloudTracks([...merged, ...newAdded]);

      return {
        ...prev,
        cloud: { ...cloud, tracks: sorted, currentTrackIndex: reindexCurrent(cloud, sorted) },
      };
    });
  }, [setSlots]);

  /**
   * Replace the Google Drive membership of the cloud slot.
   *
   * A Drive scan is authoritative for Drive rows only: WebDAV rows sharing the
   * slot survive untouched, so the two providers can never delete each other's
   * tracks. A Drive row that disappears while it is still playing is kept and
   * marked unavailable instead of vanishing mid-track.
   *
   * Callers must pass a COMPLETE scan. A truncated or cancelled listing is not
   * a membership baseline and must never reach this writer: it would look like
   * every track in an unvisited folder had been deleted.
   */
  const replaceGDriveCloudTracks = useCallback((tracks: Track[]) => {
    setSlots(prev => {
      const cloud = prev.cloud;
      const incomingIds = new Set(tracks.map(t => t.id));
      const currentPlayingId = cloud.currentTrackIndex >= 0 && cloud.currentTrackIndex < cloud.tracks.length
        ? cloud.tracks[cloud.currentTrackIndex]!.id
        : null;
      const otherSources = cloud.tracks.filter(t => t.source !== 'gdrive');
      const removedPlaying = currentPlayingId && !incomingIds.has(currentPlayingId)
        ? cloud.tracks.find(t => t.id === currentPlayingId && t.source === 'gdrive')
        : undefined;

      const sorted = sortCloudTracks([
        ...otherSources,
        ...tracks,
        ...(removedPlaying ? [{ ...removedPlaying, available: false }] : []),
      ]);

      return {
        ...prev,
        cloud: { ...cloud, tracks: sorted, currentTrackIndex: reindexCurrent(cloud, sorted) },
      };
    });
  }, [setSlots]);

  /**
   * Drops every cached row of one cloud provider from the cloud slot.
   *
   * Used by the 3-day offline cache cleanup after that provider's local caches
   * were dropped; the other provider's rows are untouched. Remote files and the
   * saved configuration are never affected.
   */
  const removeCloudSourceTracks = useCallback((source: 'webdav' | 'gdrive') => {
    setSlots(prev => {
      const cloud = prev.cloud;
      const remaining = cloud.tracks.filter(track => track.source !== source);
      if (remaining.length === cloud.tracks.length) return prev;
      return {
        ...prev,
        cloud: { ...cloud, tracks: remaining, currentTrackIndex: reindexCurrent(cloud, remaining) },
      };
    });
  }, [setSlots]);

  const updateLocalTracks = useCallback((updater: Track[] | ((prev: Track[]) => Track[])) => {
    setSlots(prev => {
      const newTracks = typeof updater === 'function' ? updater(prev.local.tracks) : updater;
      return {
        ...prev,
        local: { ...prev.local, tracks: newTracks },
      };
    });
  }, [setSlots]);

  /**
   * Push a streamed third-party track into the online slot — most-recent first,
   * de-duped by id, capped at ONLINE_MAX_TRACKS (LRU eviction from the tail).
   * The currently-playing track is never evicted. Does not change currentTrackIndex.
   */
  const addOnlineTrack = useCallback((track: Track) => {
    setSlots(prev => {
      const online = prev.online;
      // De-dup by id, push to head (most-recent first), cap via LRU from the tail.
      const filtered = online.tracks.filter(t => t.id !== track.id);
      const next = [track, ...filtered].slice(0, ONLINE_MAX_TRACKS);
      return { ...prev, online: { ...online, tracks: next } };
    });
  }, [setSlots]);

  /** In-place update of online tracks (e.g. metadata enrichment) — preserves order + index. */
  const updateOnlineTracks = useCallback((updater: Track[] | ((prev: Track[]) => Track[])) => {
    setSlots(prev => {
      const newTracks = typeof updater === 'function' ? updater(prev.online.tracks) : updater;
      return {
        ...prev,
        online: { ...prev.online, tracks: newTracks },
      };
    });
  }, [setSlots]);

  /** Replace the entire online track list (used on library restore from disk). */
  const loadOnlineTracks = useCallback((tracks: Track[]) => {
    setSlots(prev => ({
      ...prev,
      online: { ...prev.online, tracks },
    }));
  }, [setSlots]);

  /**
   * Playlist play-context slot — isolated from the online (search) LRU queue.
   * Playing a third-party playlist loads its full track list here so next/prev
   * traverses the playlist. It is ephemeral and is opened from the sidebar's
   * source-aware playlist menu rather than represented as a fixed slot button.
   */
  const loadPlaylistTracks = useCallback((tracks: Track[]) => {
    setSlots(prev => ({
      ...prev,
      playlist: { ...prev.playlist, tracks },
    }));
  }, [setSlots]);

  /** In-place update of playlist-slot tracks (e.g. lyrics enrichment). */
  const updatePlaylistTracks = useCallback((updater: Track[] | ((prev: Track[]) => Track[])) => {
    setSlots(prev => {
      const newTracks = typeof updater === 'function' ? updater(prev.playlist.tracks) : updater;
      return { ...prev, playlist: { ...prev.playlist, tracks: newTracks } };
    });
  }, [setSlots]);

  // 原地更新 cloud tracks（不做扫描合并/重排/去重），用于不改变列表顺序的细粒度更新
  // （如 clear cache 后清空失效 coverUrl）。顺序与 currentTrackIndex 均保持不变。
  const updateCloudTracks = useCallback((updater: Track[] | ((prev: Track[]) => Track[])) => {
    setSlots(prev => {
      const newTracks = typeof updater === 'function' ? updater(prev.cloud.tracks) : updater;
      return {
        ...prev,
        cloud: { ...prev.cloud, tracks: newTracks },
      };
    });
  }, [setSlots]);

  const restoreFromPersistence = useCallback((data: PersistedSlotState, tracksFromDisk: Track[], onlineTracks?: Track[]) => {
    const slotState = data.localSlot || data.cloudSlot || data.onlineSlot || data.playlistSlot
      ? data
      : migrateFromLegacyFormat(data);

    if (slotState.activeSlotId) {
      setActiveSlotId(slotState.activeSlotId);
    }

    setSlots(prev => {
      const localData = slotState.localSlot;
      const cloudData = slotState.cloudSlot;
      const onlineData = slotState.onlineSlot;
      const playlistData = slotState.playlistSlot;
      return {
        local: {
          ...prev.local,
          tracks: tracksFromDisk,
          currentTrackIndex: localData?.currentTrackIndex ?? prev.local.currentTrackIndex,
          currentTime: localData?.currentTime ?? prev.local.currentTime,
          volume: localData?.volume ?? prev.local.volume,
          playbackMode: localData?.playbackMode ?? prev.local.playbackMode,
          scrollPosition: localData?.scrollPosition ?? prev.local.scrollPosition,
          filterType: localData?.filterType ?? prev.local.filterType,
          categorySelection: localData?.categorySelection ?? prev.local.categorySelection,
        },
        cloud: {
          ...prev.cloud,
          currentTrackIndex: cloudData?.currentTrackIndex ?? prev.cloud.currentTrackIndex,
          currentTime: cloudData?.currentTime ?? prev.cloud.currentTime,
          volume: cloudData?.volume ?? prev.cloud.volume,
          playbackMode: cloudData?.playbackMode ?? prev.cloud.playbackMode,
          scrollPosition: cloudData?.scrollPosition ?? prev.cloud.scrollPosition,
          filterType: cloudData?.filterType ?? prev.cloud.filterType,
          categorySelection: cloudData?.categorySelection ?? prev.cloud.categorySelection,
        },
        online: {
          ...prev.online,
          tracks: onlineTracks ?? prev.online.tracks,
          currentTrackIndex: onlineData?.currentTrackIndex ?? prev.online.currentTrackIndex,
          currentTime: onlineData?.currentTime ?? prev.online.currentTime,
          volume: onlineData?.volume ?? prev.online.volume,
          playbackMode: onlineData?.playbackMode ?? prev.online.playbackMode,
          scrollPosition: onlineData?.scrollPosition ?? prev.online.scrollPosition,
          filterType: onlineData?.filterType ?? prev.online.filterType,
          categorySelection: onlineData?.categorySelection ?? prev.online.categorySelection,
        },
        // Playlist slot: restore saved playback context (tracks are reloaded
        // separately via loadPlaylistTracks, mirroring the online slot).
        playlist: {
          ...prev.playlist,
          currentTrackIndex: playlistData?.currentTrackIndex ?? prev.playlist.currentTrackIndex,
          currentTime: playlistData?.currentTime ?? prev.playlist.currentTime,
          volume: playlistData?.volume ?? prev.playlist.volume,
          playbackMode: playlistData?.playbackMode ?? prev.playlist.playbackMode,
          scrollPosition: playlistData?.scrollPosition ?? prev.playlist.scrollPosition,
          filterType: playlistData?.filterType ?? prev.playlist.filterType,
          categorySelection: playlistData?.categorySelection ?? prev.playlist.categorySelection,
        },
      };
    });
  }, [setActiveSlotId, setSlots]);

  return {
    slots,
    activeSlotId,
    activeSlot,
    activeTracks,
    activeTrackIndex,
    switchTo,
    updateSlot,
    setActiveTrackIndex,
    setActiveTracks,
    setActiveVolume,
    setActivePlaybackMode,
    setActiveScrollPosition,
    setActiveFilterType,
    setActiveCategorySelection,
    loadCloudTracks,
    mergeCloudTracks,
    replaceGDriveCloudTracks,
    removeCloudSourceTracks,
    updateCloudTracks,
    updateLocalTracks,
    addOnlineTrack,
    updateOnlineTracks,
    loadOnlineTracks,
    loadPlaylistTracks,
    updatePlaylistTracks,
    restoreFromPersistence,
  };
}

function migrateFromLegacyFormat(data: PersistedSlotState): { localSlot: Partial<SlotPersistenceData>; cloudSlot: Partial<SlotPersistenceData>; onlineSlot?: Partial<SlotPersistenceData>; playlistSlot?: Partial<SlotPersistenceData>; activeSlotId: SlotId } {
  const legacyLocal = data.localPlaybackContext;
  const legacyCloud = data.cloudPlaybackContext;
  const anyData = data as any;

  const localSlot: Partial<SlotPersistenceData> = {};
  const cloudSlot: Partial<SlotPersistenceData> = {};

  if (legacyLocal) {
    localSlot.currentTrackIndex = legacyLocal.trackIndex;
    localSlot.currentTime = legacyLocal.currentTime;
    localSlot.volume = legacyLocal.volume;
    localSlot.playbackMode = legacyLocal.playbackMode;
  } else {
    // 从旧格式顶层字段迁移到 localSlot
    if (anyData.currentTrackIndex !== undefined) localSlot.currentTrackIndex = anyData.currentTrackIndex;
    if (anyData.currentTime !== undefined) localSlot.currentTime = anyData.currentTime;
    if (anyData.volume !== undefined) localSlot.volume = anyData.volume;
    if (anyData.playbackMode !== undefined) localSlot.playbackMode = anyData.playbackMode;
  }

  if (legacyCloud) {
    cloudSlot.currentTrackIndex = legacyCloud.trackIndex;
    cloudSlot.currentTime = legacyCloud.currentTime;
    cloudSlot.volume = legacyCloud.volume;
    cloudSlot.playbackMode = legacyCloud.playbackMode;
  }

  const activeSlotId = data.activeSlotId || data.activeDataSource || anyData.libraryDataSource || 'local';

  logger.info('[useLibrarySlots] Migrated legacy format to slot format');

  return { localSlot, cloudSlot, activeSlotId };
}

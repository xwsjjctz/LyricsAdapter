import { isOnlineTrackSource } from '../shared/onlineMusic';
import { gdriveFileIdFromTrackId, gdriveStreamUrl } from '../shared/gdrive';
import { fetchGDriveLyrics } from '../services/gdrive/gdriveMetadataReader';
import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { cloudSources } from '../services/cloud/cloudSources';
import { Track } from '../types';
import { metadataCacheService } from '../services/storage/metadataCacheService';
import { logger } from '../services/logger';
import { webdavClient } from '../services/webdav/webdavClient';
import { buildLocalAudioUrl, buildOnlineStreamUrl } from '../services/playback/playbackSource';
import { UI } from '../constants/config';
import { addPlaybackShutdownListener, pauseAudioBeforeShutdown } from '../services/playback/playbackShutdown';
import { attachAudioPulse, isAnalysableAudioUrl } from '../services/playback/audioPulse';

const MEDIA_ERR_SRC_NOT_SUPPORTED = 4;
const subscribeCloudSources = (notify: () => void) => cloudSources.subscribe(notify);
const isDriveAuthorized = () => cloudSources.getState().driveAuthorized;

interface UsePlaybackOptions {
  tracks: Track[];
  setTracks: React.Dispatch<React.SetStateAction<Track[]>>;
  currentTrackIndex: number;
  setCurrentTrackIndex: (index: number | ((prev: number) => number)) => void;
  revokeBlobUrl: (blobUrl: string) => void;
  onTrackSwitch?: () => void;
  initialCurrentTime?: number;
}

export function usePlayback({
  tracks,
  setTracks,
  currentTrackIndex,
  setCurrentTrackIndex,
  revokeBlobUrl,
  onTrackSwitch,
  initialCurrentTime = 0
}: UsePlaybackOptions) {
  const [isPlaying, setIsPlaying] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [volume, setVolume] = useState<number>(UI.DEFAULT_VOLUME);
  const [playbackMode, setPlaybackMode] = useState<'order' | 'shuffle' | 'repeat-one'>('order');
  const [reloadToken, setReloadToken] = useState(0);

  const audioRef = useRef<HTMLAudioElement | null>(null);
  const shouldAutoPlayRef = useRef<boolean>(false);
  const waitingForCanPlayRef = useRef<boolean>(false);
  const prevAudioUrlRef = useRef<string | null>(null);
  const audioUrlReadyRef = useRef<boolean>(false);
  // Exact playback time for persistence and imperative consumers. Unlike the
  // React state below, updating this ref does not schedule a render.
  const persistedTimeRef = useRef<number>(initialCurrentTime);
  const lastNonZeroVolumeRef = useRef<number>(0.5);
  const volumeRef = useRef<number>(volume);
  // Latest global volume / mode for persistence snapshots taken outside render.
  const playbackSettingsRef = useRef({ volume, playbackMode });
  playbackSettingsRef.current = { volume, playbackMode };
  const getPlaybackSettings = useCallback(() => playbackSettingsRef.current, []);
  const currentTrackIndexRef = useRef<number>(currentTrackIndex);
  const restoredTimeRef = useRef<number>(0);
  const hasRestoredRef = useRef<boolean>(false);
  const lastTrackIdRef = useRef<string | undefined>(undefined);
  const loadedTrackIdRef = useRef<string | undefined>(undefined);
  const timeOwnerTrackIdRef = useRef<string | undefined>(undefined);
  const clockReadyTrackIdRef = useRef<string | undefined>(undefined);
  const hasObservedTrackRef = useRef(false);
  // One automatic retry per Drive track: a failed stream is usually a lapsed
  // token or a dropped connection, but a permanent failure must not loop.
  const gdriveRecoveryRef = useRef<{ trackId: string; attempts: number }>({ trackId: '', attempts: 0 });
  // Drive `.lrc` sidecars are fetched at most once per track per session.
  const gdriveLyricsAttemptedRef = useRef<Set<string>>(new Set());
  const skipTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const shutdownInFlightRef = useRef<Promise<void> | null>(null);
  const shutdownRequestedRef = useRef(false);
  const currentTrack = useMemo(() => {
    return currentTrackIndex >= 0 ? tracks[currentTrackIndex] ?? null : null;
  }, [tracks, currentTrackIndex]);

  const currentTrackId = currentTrack?.id;
  const driveAuthorized = useSyncExternalStore(subscribeCloudSources, isDriveAuthorized);
  const driveBlocked = currentTrack?.source === 'gdrive' && !driveAuthorized;

  useEffect(() => {
    const currentId = currentTrack?.id;
    if (currentId !== lastTrackIdRef.current) {
      lastTrackIdRef.current = currentId;
      // The selected track changes before the debounced source replacement.
      // Keep the old media clock unowned during that window so a trailing
      // timeupdate from the previous source cannot be attributed to the new
      // track. The very first track is safe to claim because no prior source
      // exists; subsequent sources claim ownership in the loader below.
      timeOwnerTrackIdRef.current = currentId && !hasObservedTrackRef.current
        ? currentId
        : undefined;
      if (currentId) hasObservedTrackRef.current = true;
      if (gdriveRecoveryRef.current.trackId !== (currentId ?? '')) {
        gdriveRecoveryRef.current = { trackId: currentId ?? '', attempts: 0 };
      }
      clockReadyTrackIdRef.current = undefined;
      persistedTimeRef.current = currentTrackIndex >= 0 ? initialCurrentTime : 0;
      if (currentTrackIndex >= 0) {
        hasRestoredRef.current = false;
        restoredTimeRef.current = initialCurrentTime;
      }
    }
  }, [currentTrack?.id, currentTrackIndex, initialCurrentTime]);

  useEffect(() => {
    if (!hasRestoredRef.current && initialCurrentTime > 0) {
      restoredTimeRef.current = initialCurrentTime;
      persistedTimeRef.current = initialCurrentTime;
    }
  }, [initialCurrentTime]);

  useEffect(() => {
    currentTrackIndexRef.current = currentTrackIndex;
  }, [currentTrackIndex]);

  // 清除延迟播放定时器（组件卸载时）
  useEffect(() => {
    return () => {
      if (skipTimerRef.current !== null) {
        clearTimeout(skipTimerRef.current);
      }
    };
  }, []);

  useEffect(() => {
    const stopPlayback = () => {
      shutdownRequestedRef.current = true;
      shouldAutoPlayRef.current = false;
      waitingForCanPlayRef.current = false;
      if (skipTimerRef.current !== null) {
        clearTimeout(skipTimerRef.current);
        skipTimerRef.current = null;
      }
      if (shutdownInFlightRef.current) return shutdownInFlightRef.current;

      setIsPlaying(false);
      const operation = pauseAudioBeforeShutdown(audioRef.current);
      let trackedOperation: Promise<void>;
      trackedOperation = operation.finally(() => {
        if (shutdownInFlightRef.current === trackedOperation) {
          shutdownInFlightRef.current = null;
        }
      });
      shutdownInFlightRef.current = trackedOperation;
      return trackedOperation;
    };
    const removeShutdownListener = addPlaybackShutdownListener(stopPlayback);
    const handleBeforeUnload = () => { void stopPlayback(); };
    window.addEventListener('beforeunload', handleBeforeUnload);

    return () => {
      window.removeEventListener('beforeunload', handleBeforeUnload);
      removeShutdownListener();
    };
  }, []);

  const getRandomIndex = useCallback((exclude: number, length: number) => {
    if (length <= 1) return exclude;
    let next = exclude;
    while (next === exclude) {
      next = Math.floor(Math.random() * length);
    }
    return next;
  }, []);

  const linearToExponentialVolume = useCallback((linearVolume: number): number => {
    return linearVolume * linearVolume;
  }, []);

  const releaseAudioElement = useCallback((audio: HTMLAudioElement) => {
    audio.pause();
    audio.removeAttribute('src');
    if ('srcObject' in audio) audio.srcObject = null;
    // load() after removing src aborts the previous network/file request and
    // asks Chromium to release its decoder and buffered media data promptly.
    audio.load();
  }, []);

  const replaceAudioSource = useCallback((nextUrl: string, ownerTrackId: string, force = false) => {
    const audio = audioRef.current;
    if (!audio) return;
    const currentUrl = audio.getAttribute('src') || '';
    if (!force && currentUrl === nextUrl) {
      if (nextUrl) timeOwnerTrackIdRef.current = ownerTrackId;
      return;
    }
    if (currentUrl || audio.srcObject) releaseAudioElement(audio);
    if (nextUrl) {
      // CORS mode lets the now-playing visuals read the app's own sources;
      // third-party URLs (WebDAV CDNs) keep loading without it.
      audio.crossOrigin = isAnalysableAudioUrl(nextUrl) ? 'anonymous' : null;
      audio.src = nextUrl;
      timeOwnerTrackIdRef.current = ownerTrackId;
      clockReadyTrackIdRef.current = undefined;
    } else {
      timeOwnerTrackIdRef.current = undefined;
      clockReadyTrackIdRef.current = undefined;
    }
  }, [releaseAudioElement]);

  const setAudioRef = useCallback((node: HTMLAudioElement | null) => {
    const previous = audioRef.current;
    if (!node) {
      if (previous) releaseAudioElement(previous);
      loadedTrackIdRef.current = undefined;
      timeOwnerTrackIdRef.current = undefined;
      clockReadyTrackIdRef.current = undefined;
      audioUrlReadyRef.current = false;
      waitingForCanPlayRef.current = false;
    }
    audioRef.current = node;
    attachAudioPulse(node);
    if (node) {
      const currentVolume = volumeRef.current;
      const actualVolume = linearToExponentialVolume(currentVolume);
      logger.debug('Audio element created, setting volume to:', currentVolume, '(actual:', actualVolume.toFixed(3), ')');
      node.volume = actualVolume;
    }
  }, [linearToExponentialVolume, releaseAudioElement]);

  const switchToTrackIndex = useCallback((nextIndex: number) => {
    if (nextIndex === currentTrackIndex) return;
    onTrackSwitch?.();
    setCurrentTrackIndex(nextIndex);
  }, [currentTrackIndex, onTrackSwitch, setCurrentTrackIndex]);

  // Library removal can interrupt a pending skip before the replacement row loads.
  const pausePlayback = useCallback(() => {
    shouldAutoPlayRef.current = false;
    if (skipTimerRef.current !== null) {
      clearTimeout(skipTimerRef.current);
      skipTimerRef.current = null;
    }
    audioRef.current?.pause();
    setIsPlaying(false);
  }, []);

  const togglePlay = useCallback(() => {
    if (shutdownRequestedRef.current || !audioRef.current || !currentTrack || driveBlocked) return;

    setIsPlaying(prevIsPlaying => {
      if (prevIsPlaying) {
        shouldAutoPlayRef.current = false;
        audioRef.current?.pause();
      } else {
        shouldAutoPlayRef.current = true;
        audioRef.current?.play().catch(e => logger.error('Playback failed', e));
      }
      return !prevIsPlaying;
    });
  }, [currentTrack, driveBlocked]);

  const commitCurrentTime = useCallback((nextTime: number) => {
    if (
      !currentTrackId
      || timeOwnerTrackIdRef.current !== currentTrackId
      || clockReadyTrackIdRef.current !== currentTrackId
      || !Number.isFinite(nextTime)
      || nextTime < 0
    ) return;
    persistedTimeRef.current = nextTime;
    setCurrentTime(previous => Math.abs(previous - nextTime) < 0.001 ? previous : nextTime);
  }, [currentTrackId]);

  const handleTimeUpdate = useCallback(() => {
    const audio = audioRef.current;
    if (!audio || !currentTrackId || timeOwnerTrackIdRef.current !== currentTrackId) return;
    // A timeupdate from the owned source proves its media clock is ready.
    clockReadyTrackIdRef.current = currentTrackId;
    commitCurrentTime(audio.currentTime);
  }, [commitCurrentTime, currentTrackId]);

  const handleLoadedMetadata = useCallback(() => {
    if (audioRef.current && currentTrack) {
      if (timeOwnerTrackIdRef.current !== currentTrack.id) return;
      clockReadyTrackIdRef.current = currentTrack.id;
      if (!hasRestoredRef.current && restoredTimeRef.current > 0) {
        const seekTime = Math.min(restoredTimeRef.current, audioRef.current.duration || Infinity);
        if (seekTime > 0) {
          audioRef.current.currentTime = seekTime;
          persistedTimeRef.current = seekTime;
          setCurrentTime(seekTime);
          logger.debug('[Playback] Restored time:', seekTime);
        }
        hasRestoredRef.current = true;
        restoredTimeRef.current = 0;
      }
      // Cloud sources keep the duration parsed from the remote listing/tags;
      // the streamed element's own estimate is only used for local files.
      if (currentTrack.source !== 'webdav' && currentTrack.source !== 'gdrive') {
        setTracks(prev => {
          const newTracks = [...prev];
          if (newTracks[currentTrackIndex] && audioRef.current) {
            newTracks[currentTrackIndex] = {
              ...newTracks[currentTrackIndex],
              duration: audioRef.current.duration
            };
          }
          return newTracks;
        });
      }
    }
  }, [currentTrack, currentTrackIndex, setTracks]);

  const getNextTrackIndex = useCallback((direction: 'forward' | 'backward'): number => {
    const listLength = tracks.length;
    if (listLength === 0) return -1;
    const currentIdx = currentTrackIndexRef.current;

    if (playbackMode === 'shuffle') {
      return getRandomIndex(currentIdx, listLength);
    }

    if (direction === 'forward') {
      return currentIdx < listLength - 1 ? currentIdx + 1 : 0;
    } else {
      return currentIdx > 0 ? currentIdx - 1 : listLength - 1;
    }
  }, [tracks.length, playbackMode, getRandomIndex]);

  const handleTrackEnded = useCallback(() => {
    if (shutdownRequestedRef.current) return;

    if (playbackMode === 'repeat-one') {
      if (
        audioRef.current
        && currentTrackId
        && timeOwnerTrackIdRef.current === currentTrackId
        && clockReadyTrackIdRef.current === currentTrackId
      ) {
        audioRef.current.currentTime = 0;
        clockReadyTrackIdRef.current = currentTrackId;
        persistedTimeRef.current = 0;
        setCurrentTime(0);
        shouldAutoPlayRef.current = true;
        audioRef.current.play().catch(() => {
          setIsPlaying(false);
        });
        setIsPlaying(true);
      }
      return;
    }

    const nextIndex = getNextTrackIndex('forward');
    if (nextIndex < 0) return;

    shouldAutoPlayRef.current = true;
    onTrackSwitch?.();
    setCurrentTrackIndex(nextIndex);
  }, [playbackMode, getNextTrackIndex, onTrackSwitch, setCurrentTrackIndex, currentTrackId]);

  const loadAudioFileForTrack = useCallback(async (track: Track): Promise<Track> => {
    // If already has an audioUrl (from a previous load), skip
    if (!track.filePath || track.audioUrl) {
      return track;
    }

    // Local file: use audio:// custom protocol for streaming
    // This avoids loading the entire file into memory via IPC readFile.
    // The browser's <audio> element will issue Range requests as needed.
    if (track.source !== 'webdav') {
      const audioUrl = buildLocalAudioUrl(track.filePath);
      logger.debug('[Playback] Using audio:// for:', track.title);
      return { ...track, audioUrl };
    }

    return track;
  }, []);

  // Shared play/pause helper used by the await-style branches (WebDAV + Online).
  // Normalises the play/pause tail that was previously duplicated inline.
  // The caller is responsible for any `.catch()` adaptor (Online branch needs
  // one; WebDAV relies on the outer try/catch in handleWebdav).
  const playOrPause = useCallback(async (shouldPlay: boolean) => {
    const audio = audioRef.current;
    if (!audio) return;
    if (shouldPlay && !shutdownRequestedRef.current) {
      await audio.play();
      if (shutdownRequestedRef.current || audioRef.current !== audio) {
        audio.pause();
        return;
      }
      shouldAutoPlayRef.current = false;
      setIsPlaying(true);
    } else {
      audio.pause();
    }
  }, []);

  const skipForward = useCallback(() => {
    if (shutdownRequestedRef.current || tracks.length === 0) return;

    // 清除之前的延迟定时器（快速连按时的防抖）
    if (skipTimerRef.current !== null) {
      clearTimeout(skipTimerRef.current);
    }

    // 先更新索引（视觉切换），但不触发音频加载
    shouldAutoPlayRef.current = false;
    onTrackSwitch?.();
    const nextIndex = getNextTrackIndex('forward');
    setCurrentTrackIndex(nextIndex);

    // 延迟触发自动播放：快速连按时只有最后一次会生效
    skipTimerRef.current = setTimeout(() => {
      skipTimerRef.current = null;
      if (shutdownRequestedRef.current) return;
      shouldAutoPlayRef.current = true;
      // 清除已加载标记，强制 effect 重新加载当前曲目
      loadedTrackIdRef.current = undefined;
      setReloadToken(t => t + 1);
    }, 150);
  }, [tracks.length, getNextTrackIndex, onTrackSwitch, setCurrentTrackIndex]);

  const skipBackward = useCallback(() => {
    if (shutdownRequestedRef.current || tracks.length === 0) return;

    // 清除之前的延迟定时器（快速连按时的防抖）
    if (skipTimerRef.current !== null) {
      clearTimeout(skipTimerRef.current);
    }

    // 先更新索引（视觉切换），但不触发音频加载
    shouldAutoPlayRef.current = false;
    onTrackSwitch?.();
    const nextIndex = getNextTrackIndex('backward');
    setCurrentTrackIndex(nextIndex);

    // 延迟触发自动播放：快速连按时只有最后一次会生效
    skipTimerRef.current = setTimeout(() => {
      skipTimerRef.current = null;
      if (shutdownRequestedRef.current) return;
      shouldAutoPlayRef.current = true;
      // 清除已加载标记，强制 effect 重新加载当前曲目
      loadedTrackIdRef.current = undefined;
      setReloadToken(t => t + 1);
    }, 150);
  }, [tracks.length, getNextTrackIndex, onTrackSwitch, setCurrentTrackIndex]);

  const handleSeek = useCallback((time: number) => {
    if (
      audioRef.current
      && currentTrackId
      && timeOwnerTrackIdRef.current === currentTrackId
      && clockReadyTrackIdRef.current === currentTrackId
    ) {
      audioRef.current.currentTime = time;
      persistedTimeRef.current = time;
      setCurrentTime(time);
    }
  }, [currentTrackId]);

  const handleVolumeChange = useCallback((vol: number) => {
    if (vol > 0) {
      lastNonZeroVolumeRef.current = vol;
    }
    setVolume(vol);
  }, []);

  const handleToggleMute = useCallback(() => {
    if (volume > 0) {
      lastNonZeroVolumeRef.current = volume;
      setVolume(0);
    } else {
      const restore = lastNonZeroVolumeRef.current || UI.DEFAULT_VOLUME;
      setVolume(restore);
    }
  }, [volume]);

  const handleTogglePlaybackMode = useCallback(() => {
    setPlaybackMode(prev => {
      if (prev === 'order') return 'shuffle';
      if (prev === 'shuffle') return 'repeat-one';
      return 'order';
    });
  }, []);

  const handleCanPlay = useCallback(() => {
    logger.debug('[Playback] Audio is ready to play');

    if (shutdownRequestedRef.current) {
      waitingForCanPlayRef.current = false;
      audioRef.current?.pause();
      return;
    }

    if (waitingForCanPlayRef.current && audioRef.current) {
      waitingForCanPlayRef.current = false;
      logger.debug('[Playback] Attempting playback after canplay');
      const audio = audioRef.current;
      audio.play().then(() => {
        if (shutdownRequestedRef.current || audioRef.current !== audio) {
          audio.pause();
          return;
        }
        logger.debug('[Playback] ✓ Playback started after canplay');
        setIsPlaying(true);
        shouldAutoPlayRef.current = false;
      }).catch((e) => {
        if (shutdownRequestedRef.current) {
          audio.pause();
          return;
        }
        logger.debug('[Playback] Playback failed after canplay:', e);
        setIsPlaying(false);
        shouldAutoPlayRef.current = true;
      });
    }
  }, []);

  useEffect(() => {
    if (shutdownRequestedRef.current || !audioRef.current || !currentTrack) return;

    // Chromium requests even a paused src. Keep restored Drive rows detached
    // until authorization is known, and discard play intent on sign-out.
    if (driveBlocked) {
      pausePlayback();
      waitingForCanPlayRef.current = false;
      if (audioRef.current.getAttribute('src') || audioRef.current.srcObject) {
        releaseAudioElement(audioRef.current);
      }
      loadedTrackIdRef.current = undefined;
      timeOwnerTrackIdRef.current = undefined;
      clockReadyTrackIdRef.current = undefined;
      audioUrlReadyRef.current = false;
      restoredTimeRef.current = persistedTimeRef.current;
      hasRestoredRef.current = false;
      setCurrentTime(restoredTimeRef.current);
      return;
    }

    // 跳过同曲目（id 相同）的重复加载，避免元数据刷新等操作中断正在播放的音频
    if (currentTrack.id === loadedTrackIdRef.current) {
      return;
    }

    // 防抖/快速切歌模式：仅在防抖定时器活跃时跳过音频加载
    // 避免在初始加载（启动恢复等场景）时也阻塞加载
    if (skipTimerRef.current !== null && !shouldAutoPlayRef.current) {
      // 不标记 loadedTrackIdRef，等定时器到期后 effect 重新执行
      loadedTrackIdRef.current = undefined;
      logger.debug('[Playback] Deferred play mode, skip audio load for:', currentTrack.title);
      return;
    }

    logger.debug('[Playback] Track changed:', currentTrack.title, 'index:', currentTrackIndex, 'source:', currentTrack.source);

    releaseAudioElement(audioRef.current);
    // The previous pipeline is now detached. Ownership remains empty until a
    // concrete replacement source is installed below.
    timeOwnerTrackIdRef.current = undefined;
    clockReadyTrackIdRef.current = undefined;
    loadedTrackIdRef.current = currentTrack.id;
    audioUrlReadyRef.current = false;

    if (currentTrack.source === 'gdrive') {
      // The main process proxies `gdrive://` with real Range support, so the
      // element streams exactly like a local file and never loads the whole
      // track into memory. The URL is built lazily on play.
      const fileId = currentTrack.gdriveFileId ?? gdriveFileIdFromTrackId(currentTrack.id);
      if (!fileId) {
        logger.error('[Playback] Google Drive track missing file id:', currentTrack.title);
        setIsPlaying(false);
        return;
      }
      const shouldPlay = shouldAutoPlayRef.current;
      logger.info('[Playback] Loading Google Drive audio for:', currentTrack.title, 'autoPlay:', shouldPlay);
      replaceAudioSource(gdriveStreamUrl(fileId), currentTrack.id);
      audioUrlReadyRef.current = true;
      void playOrPause(shouldPlay).catch((error: unknown) => {
        if (shutdownRequestedRef.current) return;
        logger.debug('[Playback] Google Drive play deferred to canplay:', error);
        waitingForCanPlayRef.current = true;
      });
      return;
    }

    if (currentTrack.source === 'webdav') {
      const handleWebdav = async () => {
        if (!currentTrack.webdavPath) return;
        const capturedTrackId = currentTrack.id;
        const capturedAudio = audioRef.current;
        const shouldPlay = shouldAutoPlayRef.current;
        logger.info('[Playback] Loading WebDAV audio for:', currentTrack.title, 'autoPlay:', shouldPlay);

        try {
          const cdnUrl = await webdavClient.getCdnUrl(currentTrack.webdavPath);
          if (
            shutdownRequestedRef.current
            || loadedTrackIdRef.current !== capturedTrackId
            || !audioRef.current
            || audioRef.current !== capturedAudio
          ) return;
          logger.info('[Playback] CDN URL result:', cdnUrl ? cdnUrl.substring(0, 100) + '...' : 'null');
          if (cdnUrl) {
            replaceAudioSource(cdnUrl, capturedTrackId);
            audioUrlReadyRef.current = true;
            await playOrPause(shouldPlay);
          } else {
            logger.error('[Playback] Failed to get CDN URL for:', currentTrack.webdavPath);
          }
        } catch (e: any) {
          if (e.name === 'AbortError' || shutdownRequestedRef.current) return;
          if (
            loadedTrackIdRef.current !== capturedTrackId
            || !audioRef.current
            || audioRef.current !== capturedAudio
          ) return;
          logger.error('[Playback] WebDAV playback error:', e);
          waitingForCanPlayRef.current = true;
        }
      };
      handleWebdav();
      return;
    }

    // Online streaming (any music-source plugin) via the stream:// protocol proxy.
    if (isOnlineTrackSource(currentTrack.source)) {
      const capturedTrackId = currentTrack.id;
      const capturedAudio = audioRef.current;
      const shouldPlay = shouldAutoPlayRef.current;
      const streamOnline = async () => {
        const source = currentTrack.source;
        const songmid = currentTrack.songmid;
        if (!songmid) {
          logger.error('[Playback] Online track missing songmid:', currentTrack.title);
          return;
        }
        if (
          shutdownRequestedRef.current
          || loadedTrackIdRef.current !== capturedTrackId
          || !audioRef.current
          || audioRef.current !== capturedAudio
        ) return;
        const audioUrl = buildOnlineStreamUrl(source!, songmid!);
        logger.info('[Playback] Loading online audio:', audioUrl.slice(0, 60));
        replaceAudioSource(audioUrl, capturedTrackId);
	        audioUrlReadyRef.current = true;
	        if (shouldPlay) {
	          await playOrPause(true).catch(() => {});
	        } else {
	          await playOrPause(false);
	        }
      };
      streamOnline();
      return;
    }

    if (!currentTrack.audioUrl && currentTrack.filePath) {
      logger.debug('[Playback] Lazy loading audio for:', currentTrack.title);

      loadAudioFileForTrack(currentTrack).then(updatedTrack => {
        // 先更新 tracks 数组，缓存 audioUrl 以便后续直接播放
        setTracks(prev => {
          const newTracks = [...prev];
          const idx = newTracks.findIndex(t => t.id === updatedTrack.id);
          if (idx !== -1) {
            newTracks[idx] = updatedTrack;
          }
          return newTracks;
        });

        // 防止过期异步回调：如果当前已经切到其他曲目，不设置 src 和播放
        if (shutdownRequestedRef.current || loadedTrackIdRef.current !== updatedTrack.id) {
          logger.debug('[Playback] Stale async load ignored for:', updatedTrack.title);
          return;
        }

        // 懒加载完成后直接播放，绕过 loadedTrackIdRef 守卫
        // （该守卫会拦截后续的 effect 重入，导致 play() 永远不被调用）
        const audio = audioRef.current;
        if (audio && updatedTrack.audioUrl) {
          replaceAudioSource(updatedTrack.audioUrl, updatedTrack.id);
          audioUrlReadyRef.current = true;
          if (shouldAutoPlayRef.current && !shutdownRequestedRef.current) {
            audio.play().then(() => {
              if (shutdownRequestedRef.current || audioRef.current !== audio) {
                audio.pause();
                return;
              }
              shouldAutoPlayRef.current = false;
              setIsPlaying(true);
            }).catch((e) => {
              if (shutdownRequestedRef.current) {
                audio.pause();
                return;
              }
              logger.debug('[Playback] Lazy-load play failed, waiting for canplay:', e);
              waitingForCanPlayRef.current = true;
            });
          }
        }
      });
      return;
    }

    if (!currentTrack.audioUrl) {
      logger.debug('[Playback] No audio URL available, pausing playback');
      audioRef.current.pause();
      setIsPlaying(false);
      return;
    }

    waitingForCanPlayRef.current = false;
    audioUrlReadyRef.current = true;

    if (currentTrack.audioUrl) {
      replaceAudioSource(currentTrack.audioUrl, currentTrack.id);
      const audio = audioRef.current;
      if (shouldAutoPlayRef.current && !shutdownRequestedRef.current) {
        audio.play().then(() => {
          if (shutdownRequestedRef.current || audioRef.current !== audio) {
            audio.pause();
            return;
          }
          logger.debug('[Playback] ✓ Playback started successfully');
          shouldAutoPlayRef.current = false;
          setIsPlaying(true);
        }).catch((e) => {
          if (shutdownRequestedRef.current) {
            audio.pause();
            return;
          }
          logger.debug('[Playback] Playback failed, waiting for canplay:', e);
          waitingForCanPlayRef.current = true;
        });
      }
    }
  }, [currentTrackIndex, currentTrack, loadAudioFileForTrack, playOrPause, releaseAudioElement, replaceAudioSource, setTracks, reloadToken, driveBlocked, pausePlayback]);

  useEffect(() => {
    if (!currentTrack) return;

    const hasLyrics = (currentTrack.lyrics?.length ?? 0) > 0;
    const hasSyncedLyrics = (currentTrack.syncedLyrics?.length ?? 0) > 0;
    const hasDriveSidecar = currentTrack.source === 'gdrive'
      && !driveBlocked
      && Boolean(currentTrack.gdriveLrcFileId)
      && !gdriveLyricsAttemptedRef.current.has(currentTrack.id);

    // Cached tags are only worth hydrating while some lyric text is missing;
    // a Drive `.lrc` sidecar is worth fetching while the row has no timed lyrics.
    const needsMetadata = (!hasLyrics && !hasSyncedLyrics) || (hasDriveSidecar && !hasSyncedLyrics);

    if (!needsMetadata) return;

    let cancelled = false;

    const scheduleIdle = (task: () => void) => {
      if (typeof window.requestIdleCallback === 'function') {
        return window.requestIdleCallback(task, { timeout: 2000 });
      }
      return window.setTimeout(task, 600);
    };

    scheduleIdle(async () => {
      try {
        await metadataCacheService.initialize();
        if (cancelled) return;
        const cached = metadataCacheService.get(currentTrack.id);
        if (cached) {
          setTracks(prev => {
            const idx = prev.findIndex(t => t.id === currentTrack.id);
            if (idx === -1) return prev;
            const existing = prev[idx];
            if (!existing) return prev;
            const hasLyrics = existing.lyrics && existing.lyrics.length > 0;
            const hasSynced = existing.syncedLyrics && existing.syncedLyrics.length > 0;
            if (hasLyrics || hasSynced) return prev;

            const next = [...prev];
            next[idx] = {
              ...existing,
              lyrics: cached.lyrics || existing.lyrics,
              syncedLyrics: cached.syncedLyrics || existing.syncedLyrics,
              duration: existing.duration || cached.duration,
              title: existing.title || cached.title,
              artist: existing.artist || cached.artist,
              album: existing.album || cached.album
            };
            return next;
          });
        }

        // A Drive folder may ship `Song.lrc` beside `Song.flac`; pull the
        // sidecar on demand and keep the parsed lyrics on the row (which the
        // library index then persists).
        const lrcFileId = hasDriveSidecar && isDriveAuthorized() ? currentTrack.gdriveLrcFileId : undefined;
        if (lrcFileId && !gdriveLyricsAttemptedRef.current.has(currentTrack.id)) {
          gdriveLyricsAttemptedRef.current.add(currentTrack.id);
          const sidecar = await fetchGDriveLyrics(lrcFileId);
          if (cancelled || !sidecar) return;
          setTracks(prev => {
            const idx = prev.findIndex(t => t.id === currentTrack.id);
            if (idx === -1) return prev;
            const existing = prev[idx];
            if (!existing) return prev;
            const hasLyrics = existing.lyrics && existing.lyrics.length > 0;
            const hasSynced = existing.syncedLyrics && existing.syncedLyrics.length > 0;
            if (hasLyrics && hasSynced) return prev;

            const next = [...prev];
            next[idx] = {
              ...existing,
              lyrics: hasLyrics ? existing.lyrics : sidecar.lyrics,
              ...(sidecar.syncedLyrics && !hasSynced ? { syncedLyrics: sidecar.syncedLyrics } : {}),
            };
            return next;
          });
        }
      } catch (error) {
        logger.warn('[Playback] Failed to hydrate metadata from cache:', error);
      }
    });

    return () => {
      cancelled = true;
    };
  }, [currentTrack?.id, driveBlocked]);

  useEffect(() => {
    if (!currentTrack) return;

    const currentAudioUrl = currentTrack.audioUrl;
    const previousAudioUrl = prevAudioUrlRef.current;

    if (previousAudioUrl && previousAudioUrl.startsWith('blob:') && previousAudioUrl !== currentAudioUrl) {
      logger.debug('[Playback] Cleaning up previous blob URL:', previousAudioUrl);
      revokeBlobUrl(previousAudioUrl);
    }

    prevAudioUrlRef.current = currentAudioUrl;
  }, [currentTrack?.audioUrl, revokeBlobUrl]);

  useEffect(() => {
    volumeRef.current = volume;
    if (audioRef.current) {
      const actualVolume = linearToExponentialVolume(volume);
      logger.debug('Volume changed to:', volume, '(actual:', actualVolume.toFixed(3), ')');
      audioRef.current.volume = actualVolume;
    }
  }, [volume, linearToExponentialVolume]);

  const handleAudioError = useCallback((e: React.SyntheticEvent<HTMLAudioElement>) => {
    const audio = e.target as HTMLAudioElement;

    if (!audio.src || audio.src === window.location.href) {
      return;
    }

    if (shutdownRequestedRef.current) {
      shouldAutoPlayRef.current = false;
      waitingForCanPlayRef.current = false;
      audio.pause();
      setIsPlaying(false);
      return;
    }

    logger.error('[Playback] Audio error:', e);
    logger.error('[Playback] Audio error code:', audio.error?.code);
    logger.error('[Playback] Audio error message:', audio.error?.message);
    logger.error('[Playback] Current audio src:', audio.src);

    const shouldResumeAfterRecovery = !audio.paused || shouldAutoPlayRef.current;
    setIsPlaying(false);
    waitingForCanPlayRef.current = false;

    if (currentTrack && audio.error?.code === MEDIA_ERR_SRC_NOT_SUPPORTED) {
      if (currentTrack.source === 'webdav') {
        logger.warn('[Playback] CDN URL not supported, retrying with fresh URL');
        webdavClient.clearCdnCache();

        const currentTimeBeforeError = audio.currentTime || currentTime;
        const failedTrackId = currentTrack.id;
        const failedAudio = audioRef.current;
        (async () => {
          try {
            if (!currentTrack.webdavPath || !audioRef.current) return;
            const freshCdnUrl = await webdavClient.getCdnUrl(currentTrack.webdavPath);
            if (
              shutdownRequestedRef.current
              || !freshCdnUrl
              || !audioRef.current
              || loadedTrackIdRef.current !== failedTrackId
              || audioRef.current !== failedAudio
            ) return;
            logger.info('[Playback] WebDAV recovery: got fresh CDN URL, resuming playback');

            replaceAudioSource(freshCdnUrl, failedTrackId, true);
            audioUrlReadyRef.current = true;
            shouldAutoPlayRef.current = true;
            waitingForCanPlayRef.current = true;

            if (currentTimeBeforeError > 0) {
              hasRestoredRef.current = false;
              restoredTimeRef.current = currentTimeBeforeError;
            }
          } catch (e) {
            logger.error('[Playback] WebDAV recovery failed:', e);
          }
        })();
      } else if (currentTrack.source === 'gdrive') {
        // A Drive stream fails this way when authorization lapsed or the
        // proxied connection dropped. Reload once through the normal loader;
        // a second failure keeps playback paused instead of looping.
        const attempts = gdriveRecoveryRef.current.attempts;
        if (attempts >= 1 || !shouldResumeAfterRecovery) {
          logger.warn('[Playback] Google Drive stream failed; leaving playback paused:', currentTrack.title);
          shouldAutoPlayRef.current = false;
        } else {
          gdriveRecoveryRef.current = { trackId: currentTrack.id, attempts: attempts + 1 };
          logger.warn('[Playback] Google Drive stream failed, retrying once:', currentTrack.title);
          loadedTrackIdRef.current = undefined;
          audioUrlReadyRef.current = false;
          shouldAutoPlayRef.current = true;
          setReloadToken(token => token + 1);
        }
      } else if (
        currentTrack.filePath
        && (currentTrack.audioUrl?.startsWith('blob:') || audio.src.startsWith('blob:'))
      ) {
        logger.warn('[Playback] Audio source failed, re-loading local file');
        loadedTrackIdRef.current = undefined;
        audioUrlReadyRef.current = false;
        shouldAutoPlayRef.current = shouldResumeAfterRecovery;
        setTracks(prev => {
          const newTracks = [...prev];
          const idx = newTracks.findIndex(t => t.id === currentTrack.id);
          if (idx !== -1) {
            const track = newTracks[idx];
            if (!track) return newTracks;
            newTracks[idx] = { ...track, audioUrl: '' };
          }
          return newTracks;
        });
        setReloadToken(token => token + 1);
      } else {
        shouldAutoPlayRef.current = false;
      }
    } else {
      shouldAutoPlayRef.current = false;
    }
  }, [currentTrack, currentTime, replaceAudioSource, setTracks]);

  const selectTrack = useCallback((idx: number) => {
    if (shutdownRequestedRef.current) return;
    if (tracks[idx]?.source === 'gdrive' && !driveAuthorized) return;

    shouldAutoPlayRef.current = true;
    if (idx === currentTrackIndex) {
      // 选中同一首曲目：直接恢复播放（switchToTrackIndex 会跳过同 index 的切换）
      setIsPlaying(true);
      audioRef.current?.play().catch(e => logger.error('[Playback] Resume playback failed', e));
      return;
    }
    switchToTrackIndex(idx);
    setIsPlaying(true);
  }, [switchToTrackIndex, currentTrackIndex, tracks, driveAuthorized]);

  const getCurrentPlaybackTime = useCallback((): number => {
    if (!currentTrackId) return 0;
    if (driveBlocked && lastTrackIdRef.current === currentTrackId) return persistedTimeRef.current;

    // A committed track switch can be observed before its effects replace the
    // media source. Never attribute a clock owned by the previous track to the
    // new persistence record during that window.
    if (timeOwnerTrackIdRef.current !== currentTrackId) {
      return currentTrackIndex >= 0 ? initialCurrentTime : 0;
    }

    // Preserve a restored position until loadedmetadata has applied it. Once
    // the current track owns the media element, read the element directly so
    // close snapshots are not limited by the browser's timeupdate cadence.
    if (!hasRestoredRef.current && restoredTimeRef.current > 0) {
      return restoredTimeRef.current;
    }
    if (clockReadyTrackIdRef.current === currentTrackId && audioRef.current) {
      const audioTime = audioRef.current.currentTime;
      if (Number.isFinite(audioTime) && audioTime >= 0) return audioTime;
    }
    return persistedTimeRef.current;
  }, [currentTrackId, currentTrackIndex, initialCurrentTime, driveBlocked]);

  // Chromium throttles both `timeupdate` and requestAnimationFrame while an
  // Electron window is minimized. Resample the media clock as soon as the
  // renderer becomes visible again so every progress UI snaps to the real
  // playback position instead of replaying stale state and slowly catching up.
  useEffect(() => {
    let followUpFrame: number | null = null;

    const syncFromMediaClock = () => {
      if (
        !currentTrackId
        || timeOwnerTrackIdRef.current !== currentTrackId
        || clockReadyTrackIdRef.current !== currentTrackId
      ) return;
      commitCurrentTime(getCurrentPlaybackTime());
    };

    const syncNowAndNextFrame = () => {
      syncFromMediaClock();
      if (followUpFrame !== null) window.cancelAnimationFrame(followUpFrame);
      followUpFrame = window.requestAnimationFrame(() => {
        followUpFrame = null;
        syncFromMediaClock();
      });
    };

    const handleVisibilityChange = () => {
      if (document.visibilityState === 'visible') syncNowAndNextFrame();
    };

    document.addEventListener('visibilitychange', handleVisibilityChange);
    window.addEventListener('focus', syncNowAndNextFrame);
    window.addEventListener('pageshow', syncNowAndNextFrame);
    return () => {
      document.removeEventListener('visibilitychange', handleVisibilityChange);
      window.removeEventListener('focus', syncNowAndNextFrame);
      window.removeEventListener('pageshow', syncNowAndNextFrame);
      if (followUpFrame !== null) window.cancelAnimationFrame(followUpFrame);
    };
  }, [commitCurrentTime, currentTrackId, getCurrentPlaybackTime]);

  return {
    audioRef,
    setAudioRef,
    currentTrack,
    isPlaying,
    setIsPlaying,
    currentTime,
    setCurrentTime,
    volume,
    setVolume,
    playbackMode,
    setPlaybackMode,
    togglePlay,
    pausePlayback,
    skipForward,
    skipBackward,
    handleSeek,
    handleTimeUpdate,
    handleLoadedMetadata,
    handleTrackEnded,
    handleCanPlay,
    handleVolumeChange,
    handleToggleMute,
    handleTogglePlaybackMode,
    handleAudioError,
    selectTrack,
    loadAudioFileForTrack,
    waitingForCanPlayRef,
    audioUrlReadyRef,
    persistedTimeRef,
    getCurrentPlaybackTime,
    getPlaybackSettings,
    shouldAutoPlayRef,
  };
}

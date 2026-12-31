import React, { useCallback, useEffect, useState } from 'react';
import ErrorBoundary from './components/ErrorBoundary';
import { LibrarySlot, Track, ViewMode } from './types';
import { getDesktopAPI } from './services/desktopAdapter';
import type { LibrarySettings } from './services/storage/libraryStorage';
import { subscribeMusicPluginSecrets, syncOnlineCookiesToMain } from './services/online/musicSources';
import { qqCredentialManager } from './services/online/qqCredentialManager';
import { useLibraryLoad } from './hooks/useLibraryLoad';
import { useLibraryActions } from './hooks/useLibraryActions';
import { useShortcuts } from './hooks/useShortcuts';
import { commandPalette } from './hooks/useCommandPalette';
import AppShell from './components/AppShell';
import { useOnlineMusicIntegration } from './hooks/useOnlineMusicIntegration';
import { useAppLifecycle } from './hooks/useAppLifecycle';
import { useAppClosePreparation } from './hooks/useAppClosePreparation';
import { useImportRouting } from './hooks/useImportRouting';
import { useLibraryWorkspace } from './hooks/useLibraryWorkspace';
import { createLibraryState, LibraryStateProvider } from './stores/libraryState';
import type { OnlineSource } from './services/online/onlineMusicProvider';
import { usePlayerRuntime } from './hooks/usePlayerRuntime';
import { useAppUI } from './hooks/useAppUI';
import { useMusicPlugins } from './stores/musicPluginStore';
import { usePlayerController } from './controllers/usePlayerController';
import { useLibraryController } from './controllers/useLibraryController';
import { usePlayerViewModel } from './viewmodels/usePlayerViewModel';
import { useLibraryViewModel } from './viewmodels/useLibraryViewModel';
import { useOnlineViewModel } from './viewmodels/useOnlineViewModel';
import { useImportViewModel } from './viewmodels/useImportViewModel';
import { useCloudViewModel } from './viewmodels/useCloudViewModel';
import { usePlaylistViewModel } from './viewmodels/usePlaylistViewModel';
import { useLibraryCloudSync } from './hooks/useLibraryCloudSync';
import { useGoogleDriveSync } from './hooks/useGoogleDriveSync';
import { useCloudSources } from './hooks/useCloudSources';
import { useCloudSourceHealthMonitor } from './hooks/useCloudSourceHealth';
import { gdriveSyncService } from './services/gdrive/gdriveSyncService';
import { useMediaSession } from './hooks/useMediaSession';
import { useSystemLyrics } from './hooks/useSystemLyrics';
import { useLyricsAutoMatch } from './hooks/useLyricsAutoMatch';
import { revealStartupScreen } from './services/startupScreen';

declare global {
  interface Window {
    __DEV__?: boolean;
  }
}

const openPaletteMusicSearch = () => commandPalette.open('library');

const AppContent: React.FC = () => {
  const { sources } = useMusicPlugins();
  const hasQQPlugin = sources.includes('qq');
  const ui = useAppUI();
  const {
    viewMode,
    transitionToView,
    isFocusMode,
    setIsFocusMode,
    markTrackSwitch,
    openSettings,
    toggleSettings,
  } = ui;
  const [libraryState] = useState(createLibraryState);
  const {
    slots,
    getSlots,
    activeSlotId,
    activeTracks,
    activeTrackIndex,
    switchTo,
    updateSlot,
    setActiveTrackIndex,
    setActiveTracks,
    loadCloudTracks,
    mergeCloudTracks,
    replaceGDriveCloudTracks,
    removeCloudSourceTracks,
    updateLocalTracks,
    addOnlineTrack,
    updateOnlineTracks,
    loadOnlineTracks,
    loadPlaylistTracks,
    updatePlaylistTracks,
    restoreFromPersistence,
    viewSlot,
    setViewSlot,
    libraryContentRef,
    pendingSlotLocate,
    cloudWritable,
    handleSwitchSlot,
    handleSlotLocatePrepared,
    handleSlotContentReady,
    handleLibraryScrollPositionChange,
    handleCategoryChange,
    getLiveScrollPosition,
  } = useLibraryWorkspace(libraryState);
  const {
    audioRef,
    setAudioRef,
    currentTrack,
    isPlaying,
    setIsPlaying,
    currentTime,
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
    persistedTimeRef,
    getCurrentPlaybackTime,
    getPlaybackSettings,
    shouldAutoPlayRef,
    setRestoreTime,
    activeBlobUrlsRef,
    createTrackedBlobUrl,
    revokeBlobUrl,
  } = usePlayerRuntime({
    activeTracks,
    activeTrackIndex,
    setActiveTracks,
    setActiveTrackIndex,
    onTrackSwitch: markTrackSwitch,
  });
  const getAppPersistenceData = useCallback((): LibrarySettings => {
    const { slots: snapshot, activeSlotId: activeId } = libraryState.getState();
    const activePlaybackTime = getCurrentPlaybackTime();
    // Volume and mode are global while playing; they are saved on the active slot.
    const activeSettings = getPlaybackSettings();
    // The viewed slot's scroll position lives in a ref until scrolling pauses,
    // so read it live here instead of persisting a value up to one debounce
    // window old.
    const liveScroll = getLiveScrollPosition();
    const extractSlotData = (slot: LibrarySlot) => ({
      currentTrackIndex: slot.currentTrackIndex,
      // Inactive slots are committed explicitly when playback crosses slot
      // boundaries. Only the active slot reads the ref-backed live clock.
      currentTime: slot.id === activeId ? activePlaybackTime : slot.currentTime,
      volume: slot.id === activeId ? activeSettings.volume : slot.volume,
      playbackMode: slot.id === activeId ? activeSettings.playbackMode : slot.playbackMode,
      scrollPosition: slot.id === liveScroll.slot ? liveScroll.position : slot.scrollPosition,
      filterType: slot.filterType,
      categorySelection: slot.categorySelection,
    });

    return {
      localSlot: extractSlotData(snapshot.local),
      cloudSlot: extractSlotData(snapshot.cloud),
      onlineSlot: extractSlotData(snapshot.online),
      playlistSlot: extractSlotData(snapshot.playlist),
      activeSlotId: activeId,
    };
  }, [getCurrentPlaybackTime, getLiveScrollPosition, getPlaybackSettings, libraryState]);
  const player = usePlayerViewModel({
    currentTrack,
    isPlaying,
    currentTime,
    volume,
    playbackMode,
    getCurrentPlaybackTime,
    togglePlay,
    skipForward,
    skipBackward,
    handleSeek,
    handleVolumeChange,
    handleToggleMute,
    handleTogglePlaybackMode,
    setPlaybackMode,
  });
  useMediaSession({
    currentTrack: player.currentTrack,
    isPlaying: player.isPlaying,
    currentTime: player.currentTime,
    duration: player.duration,
    getCurrentPlaybackTime: player.getCurrentPlaybackTime,
    togglePlay: player.togglePlay,
    next: player.next,
    previous: player.previous,
    seek: player.seek,
  });
  useSystemLyrics({
    currentTrack: player.currentTrack,
    currentTime: player.currentTime,
    isPlaying: player.isPlaying,
    getCurrentPlaybackTime: player.getCurrentPlaybackTime,
    togglePlay: player.togglePlay,
    next: player.next,
    previous: player.previous,
  });
  const playerController = usePlayerController({
    activeSlotId,
    viewSlot,
    localTracks: slots.local.tracks,
    cloudTracks: slots.cloud.tracks,
    setViewSlot,
    updateSlot,
    switchTo,
    addOnlineTrack,
    updateOnlineTracks,
    onlineTracks: slots.online.tracks,
    onlineCurrentIndex: slots.online.currentTrackIndex,
    loadPlaylistTracks,
    updatePlaylistTracks,
    playlistTracks: slots.playlist.tracks,
    playlistCurrentIndex: slots.playlist.currentTrackIndex,
    audioRef,
    shouldAutoPlayRef,
    selectTrack,
    setIsPlaying,
    setRestoreTime,
    markTrackSwitch,
  });
  const {
    fileInputRef,
    handleDropFiles,
    handleFileInputChange,
    importProgress,
    handleImportClick,
    handleImportFolderClick,
    handleViewDropFilePaths,
    importDisabled,
  } = useImportRouting({
    localTracks: slots.local.tracks,
    updateLocalTracks,
    activeTrackIndex,
    isPlaying,
    currentTrack,
    volume,
    playbackMode,
    createTrackedBlobUrl,
    persistedTimeRef,
    getPersistenceData: getAppPersistenceData,
    mergeCloudTracks,
    viewSlot,
    cloudWritable,
  });
  const { handleReloadFiles } = useLibraryActions({
    tracks: activeTracks,
    setTracks: setActiveTracks,
    createTrackedBlobUrl,
  });
  const importVm = useImportViewModel({
    fileInputRef,
    importProgress,
    importDisabled,
    importClick: handleImportClick,
    importFolderClick: handleImportFolderClick,
    dropFiles: handleDropFiles,
    dropFilePaths: handleViewDropFilePaths,
    onFileInputChange: handleFileInputChange,
    reloadFiles: handleReloadFiles,
  });
  const libraryController = useLibraryController({
    viewSlot,
    activeSlotId,
    slots,
    getSlots,
    updateSlot,
    updateLocalTracks,
    getAppPersistenceData,
    audioRef,
    setIsPlaying,
    pausePlayback,
    revokeBlobUrl,
  });
  const library = useLibraryViewModel({
    slots,
    activeSlotId,
    viewSlot,
    cloudWritable,
    switchViewSlot: handleSwitchSlot,
    selectTrack: playerController.handleTrackSelect,
    removeTrack: libraryController.removeTrack,
    removeTracks: libraryController.removeTracks,
    reorder: libraryController.reorderTracks,
    swap: libraryController.swapTracks,
    updateTrack: libraryController.updateTrack,
  });
  // Library mutations (remove / batch-remove / reorder / updateTrack /
  // selectTrack / switchViewSlot) are now consumed via the library ViewModel;
  // the per-handler delegates that lived here were removed by the Phase 4
  // LibraryViewModel wiring.

  const libraryReady = useLibraryLoad({
    restoreFromPersistence,
    getPersistenceData: getAppPersistenceData,
    getSlotsSnapshot: getSlots,
    slots,
    setLocalTracks: updateLocalTracks,
    loadCloudTracks,
    loadOnlineTracks,
    loadPlaylistTracks,
    setIsPlaying,
    setVolume,
    setPlaybackMode,
    volume,
    playbackMode,
    currentPlaybackTime: currentTime,
    updateSlot,
    onLibrarySettingsRestored: ({ activeSlotId: restoredSlotId, currentTime: restoredTime }) => {
      if (restoredSlotId) {
        setRestoreTime(restoredTime ?? 0);
        switchTo(restoredSlotId);
        // The playlist slot is a play context rather than a persisted browse
        // destination, so keep the restored library view on a real source.
        setViewSlot(restoredSlotId === 'playlist' ? 'local' : restoredSlotId);
        // No locate here: the library reopens at its saved scroll offset.
      }
    },
  });

  useEffect(() => {
    if (libraryReady) return revealStartupScreen();
  }, [libraryReady]);

  // Local tracks without lyrics get them looked up in the background.
  const getLocalTracks = useCallback(() => getSlots().local.tracks, [getSlots]);
  useLyricsAutoMatch({
    ready: libraryReady,
    localTracks: slots.local.tracks,
    getLocalTracks,
    currentTrackId: currentTrack?.id,
    applyMatchedLyrics: libraryController.applyMatchedLyrics,
  });

  // Sync QQ / NetEase cookies to the main-process streaming proxy on mount.
  useEffect(() => {
    void syncOnlineCookiesToMain();
    return subscribeMusicPluginSecrets();
  }, []);

  // Renew the QQ Music musickey before it expires (no-op without a stored credential).
  useEffect(() => {
    if (!hasQQPlugin) return;
    qqCredentialManager.start();
    return () => qqCredentialManager.stop();
  }, [hasQQPlugin]);

  // Download-complete (add to local library) now lives in the library controller;
  // AppContent delegates. (Phase 2 boundary completion — see roadmap §4.)
  const handleDownloadComplete = useCallback(
    (track: Track) => libraryController.addDownloadedTrack(track),
    [libraryController],
  );
  // Reorder and track-selection are now consumed via the library/player
  // ViewModels; the per-handler delegates that lived here were removed by the
  // Phase 4 wiring.
  const { onlineProgress, handleOnlineDownload, handleOnlineUpload } = useOnlineMusicIntegration({
    openSettings,
    mergeCloudTracks,
    onDownloadComplete: handleDownloadComplete,
  });
  const online = useOnlineViewModel({
    progress: onlineProgress,
    playSong: playerController.playOnlineSong,
    addSong: playerController.addOnlineSong,
    download: handleOnlineDownload,
    upload: handleOnlineUpload,
    navigateToTrack: playerController.handleSearchNavigate,
  });

  const handleOpenPlaylist = useCallback(async (
    source: OnlineSource,
    playlistId: string,
    playlistTitle: string,
    totalTrackCount: number,
  ) => {
    // Show the playlist (and its loading state) right away instead of waiting
    // for the first page; openOnlinePlaylistInLibrary resets its state synchronously.
    const loading = playerController.openOnlinePlaylistInLibrary(source, playlistId, playlistTitle, totalTrackCount);
    loading.catch(() => undefined); // still rethrown by `await loading` below
    await handleSwitchSlot('playlist');
    // Playlists always open on the poster wall.
    if (viewMode !== ViewMode.WALL) transitionToView(ViewMode.WALL);
    await loading;
  }, [handleSwitchSlot, playerController, transitionToView, viewMode]);
  const playlist = usePlaylistViewModel({
    loadState: playerController.libraryPlaylistLoadState,
    browsingTracks: playerController.libraryBrowsingTracks,
    open: handleOpenPlaylist,
    loadMore: playerController.loadMorePlaylistInLibrary,
    playTrack: playerController.playLibraryPlaylistTrack,
  });

  // Cloud tracks load (and refresh) regardless of which view is on screen.
  const cloudSync = useLibraryCloudSync({
    dataSource: viewSlot,
    onLoadCloudTracks: loadCloudTracks,
    onMergeCloudTracks: mergeCloudTracks,
  });
  // Google Drive shares the cloud slot with WebDAV but syncs its own membership.
  const gdriveSyncState = useGoogleDriveSync({
    dataSource: viewSlot,
    onReplaceGDriveTracks: replaceGDriveCloudTracks,
  });
  // Which built-in cloud providers are ready (WebDAV account and/or Drive folder).
  const cloudSources = useCloudSources();
  // Connectivity health + the 3-day offline cache rule; removal goes through the
  // cloud slot's writer, so no component writes slot state directly.
  useCloudSourceHealthMonitor({
    ready: libraryReady,
    dataSource: viewSlot,
    removeSourceTracks: removeCloudSourceTracks,
  });
  const refreshCloudTracks = cloudSync.refreshCloudTracks;
  // The cloud view's refresh button refreshes both providers of that slot; each
  // one only rewrites its own rows.
  const refreshCloud = useCallback(async () => {
    await Promise.allSettled([
      refreshCloudTracks(),
      gdriveSyncService.syncIfConfigured(),
    ]);
  }, [refreshCloudTracks]);
  // The cloud progress bar serves whichever provider is currently loading.
  const cloudLoadProgress = cloudSync.loadProgress
    ?? (gdriveSyncState.status === 'syncing'
      ? { loaded: gdriveSyncState.loaded, total: gdriveSyncState.total }
      : null);
  const cloud = useCloudViewModel({
    loadProgress: cloudLoadProgress,
    refresh: refreshCloud,
    hasConfiguredSource: cloudSources.hasConfiguredSource,
    cloudTrackCount: slots.cloud.tracks.length,
    sources: {
      webdavConfigured: cloudSources.webdavConfigured,
      driveReady: cloudSources.driveReady,
      initialized: cloudSources.initialized,
    },
  });

  // The playlist lyrics sliding-window effect (current ± 1 prefetch + eviction)
  // now runs inside the player controller, keyed on playlistCurrentIndex.
  const importMusic = useCallback(() => {
    if (libraryReady && !importDisabled) handleImportClick();
  }, [libraryReady, importDisabled, handleImportClick]);
  const showShortcuts = useCallback(() => openSettings('shortcuts'), [openSettings]);
  const toggleLibraryLayoutRef = React.useRef<(() => void) | null>(null);
  useShortcuts({
    toggleLibraryLayoutRef,
    isFocusMode,
    isPlaying,
    setIsFocusMode,
    openSettings: toggleSettings,
    importMusic,
    showShortcuts,
    togglePlay,
    skipForward,
    skipBackward,
    handleSeek,
    volume,
    setVolume,
    handleToggleMute,
    handleTogglePlaybackMode,
    toggleCommandPalette: commandPalette.toggle,
    openMusicSearch: openPaletteMusicSearch,
    currentTime,
    duration: currentTrack?.duration || 0
  });
  useAppLifecycle({ activeBlobUrlsRef });
  useAppClosePreparation();

  const desktopAPISync = getDesktopAPI();
  const platform = desktopAPISync?.platform || '';
  const isLinux = platform === 'linux';
  const audioElement = currentTrack ? (
    <audio
      ref={setAudioRef}
      preload="metadata"
      onTimeUpdate={handleTimeUpdate}
      onLoadedMetadata={handleLoadedMetadata}
      onLoadedData={handleLoadedMetadata}
      onEnded={handleTrackEnded}
      onCanPlay={handleCanPlay}
      onError={handleAudioError}
    />
  ) : null;

  return (
    <LibraryStateProvider value={libraryState}>
    <AppShell
      toggleLibraryLayoutRef={toggleLibraryLayoutRef}
      ui={ui}
      library={library}
      player={player}
      importVm={importVm}
      online={online}
      cloud={cloud}
      playlist={playlist}
      pendingSlotLocate={pendingSlotLocate}
      handleSlotLocatePrepared={handleSlotLocatePrepared}
      handleSlotContentReady={handleSlotContentReady}
      handleLibraryScrollPositionChange={handleLibraryScrollPositionChange}
      handleCategoryChange={handleCategoryChange}
      libraryContentRef={libraryContentRef}
      audioElement={audioElement}
      isLinux={isLinux}
    />
    </LibraryStateProvider>
  );
};

const App: React.FC = () => (
  <ErrorBoundary>
    <AppContent />
  </ErrorBoundary>
);

export default App;

import React, { type ReactElement, useCallback, useEffect, useMemo, useState } from 'react';
import { SlotId, ViewMode } from '../types';
import { useLibraryState } from '../stores/libraryState';
import type { PlaylistInfo } from '../services/online/onlineMusicProvider';
import TitleBar from './TitleBar';
import Controls from './Controls';
import FocusMode from './focus-mode/FocusMode';
import LibraryWallView from './library/LibraryWallView';
import LibraryView from './library/LibraryView';
import type { LibraryCollection } from './library/LibraryCollectionHeader';
import { toCoverThumb } from '../services/covers/coverUrl';
import DownloadStatusPill from './wall/DownloadStatusPill';
import WelcomePreview from './wall/WelcomePreview';
import SettingsSurface, { NativeSettingsPrewarm } from './settings/SettingsSurface';
import CommandPalette from './palette/CommandPalette';
import PlaylistSwitcher from './playlist-switcher/PlaylistSwitcher';
import type { CloudSourceFilterValue, CloudSourceId } from '../shared/cloudSources';
import { CLOUD_SOURCE_IDS } from '../shared/cloudSources';
import { getHiddenCloudSources, selectVisibleCloudTracks } from '../services/cloud/cloudSourceHealth';
import { useCloudSourceHealthState } from '../hooks/useCloudSourceHealth';
import { getDesktopAPI } from '../services/desktopAdapter';
import { logger } from '../services/logger';
import type { PlaylistSwitchItem } from './playlist-switcher/types';
import type { PaletteLibrarySources } from './palette/usePaletteItems';
import { useAppCommands, type AppCommandHandlers } from '../commands/useAppCommands';
import type { PaletteSourceSlot } from '../commands/buildAppCommands';
import { useWindowVisible } from '../hooks/useWindowVisible';
import { notify } from '../services/notificationService';
import { IMPORTABLE_AUDIO_ACCEPT } from '../shared/audioFormats';
import { useTranslation } from 'react-i18next';
import type { useAppUI } from '../hooks/useAppUI';
import type { useLibraryViewModel } from '../viewmodels/useLibraryViewModel';
import type { usePlayerViewModel } from '../viewmodels/usePlayerViewModel';
import type { useImportViewModel } from '../viewmodels/useImportViewModel';
import type { useOnlineViewModel } from '../viewmodels/useOnlineViewModel';
import type { useCloudViewModel } from '../viewmodels/useCloudViewModel';
import type { usePlaylistViewModel } from '../viewmodels/usePlaylistViewModel';

// The single application shell. AppContent owns wiring while this component
// remains presentational; all state and user intents arrive via props.
//
// Layout: the poster wall (library or search results) always fills the
// window. Settings float over it as a glass sheet, the control bar floats at
// the bottom, and every other entry point lives in the Cmd+K palette.

interface AppShellProps {
  ui: ReturnType<typeof useAppUI>;
  library: ReturnType<typeof useLibraryViewModel>;
  player: ReturnType<typeof usePlayerViewModel>;
  importVm: ReturnType<typeof useImportViewModel>;
  online: ReturnType<typeof useOnlineViewModel>;
  cloud: ReturnType<typeof useCloudViewModel>;
  // Playlist browse/play decoupling: the playlist being browsed on the wall
  // (viewSlot === 'playlist') is shown from its browsing tracks rather than
  // the 'playlist' play slot, so opening a playlist never interrupts playback.
  playlist: ReturnType<typeof usePlaylistViewModel>;
  // Slot state (slots, the play context and the browsed source) is read from
  // the library store; the props below are view wiring.
  pendingSlotLocate: { slot: SlotId; token: number } | null | undefined;
  handleSlotLocatePrepared: (token: number) => void;
  // The classic list view reports its own entrance, scroll offset and category.
  handleSlotContentReady: (slot: SlotId) => void;
  handleLibraryScrollPositionChange: (position: number) => void;
  handleCategoryChange: (selection: string | null) => void;
  libraryContentRef: React.RefObject<HTMLDivElement>;
  audioElement: ReactElement | null;
  isLinux: boolean;
}

const AppShell: React.FC<AppShellProps> = ({
  ui,
  library,
  player,
  importVm,
  online,
  cloud,
  playlist,
  pendingSlotLocate,
  handleSlotLocatePrepared,
  handleSlotContentReady,
  handleLibraryScrollPositionChange,
  handleCategoryChange,
  libraryContentRef,
  audioElement,
  isLinux,
}) => {
  const { t } = useTranslation();
  const slots = useLibraryState(state => state.slots);
  const viewSlot = useLibraryState(state => state.viewSlot);
  const activeTracks = useLibraryState(state => state.slots[state.activeSlotId].tracks);
  const windowVisible = useWindowVisible();
  const {
    viewMode,
    pageContentRef,
    isFocusMode,
    setIsFocusMode,
    floatingPanel,
    handleNavigate,
    settingsSection,
    settingsBlock,
    openSettings,
    closeSettings,
    libraryLayout,
    setLibraryLayout,
    autoLocateToken,
    locateRequest,
    requestLocate,
    handleLocateRequestHandled,
  } = ui;

  // A browsed playlist always shows its own (possibly still loading) tracks,
  // never the previously played playlist held in the 'playlist' play slot.
  const playlistState = playlist.loadState;
  const isBrowsingPlaylist = viewSlot === 'playlist' && !!playlistState.playlistId;
  const shownTracks = isBrowsingPlaylist ? playlist.browsingTracks : library.slots[library.viewSlot].tracks;
  const playShownTrack = viewSlot === 'playlist' && playlist.browsingTracks.length > 0
    ? playlist.playTrack
    : library.selectTrack;
  // Identity of the shown list, used to restore the wall’s scroll position.
  const librarySourceKey = viewSlot === 'playlist' && playlistState.playlistId
    ? `playlist:${playlistState.source}:${playlistState.playlistId}`
    : viewSlot;

  // ---- Cloud sources ------------------------------------------------------
  // The cloud slot mixes WebDAV and Google Drive rows. Providers that are
  // unreachable (or no longer configured) keep their cached rows hidden, and a
  // source menu on the collection title switches between what is available.
  // Every selection still resolves to the slot's real index.
  const cloudHealth = useCloudSourceHealthState();
  const hiddenCloudSources = useMemo<ReadonlySet<CloudSourceId>>(
    () => getHiddenCloudSources(cloudHealth, cloud.sources),
    [cloud.sources, cloudHealth],
  );
  const availableCloudSources = useMemo<CloudSourceId[]>(() => (
    CLOUD_SOURCE_IDS.filter(source => (
      !hiddenCloudSources.has(source)
      && (source === 'webdav' ? cloud.sources.webdavConfigured : cloud.sources.driveReady)
    ))
  ), [cloud.sources.driveReady, cloud.sources.webdavConfigured, hiddenCloudSources]);
  const [cloudSourceFilter, setCloudSourceFilter] = useState<CloudSourceFilterValue>('all');

  // A filter on a provider that just went offline falls back to every source.
  useEffect(() => {
    if (cloudSourceFilter !== 'all' && !availableCloudSources.includes(cloudSourceFilter)) {
      setCloudSourceFilter('all');
    }
  }, [availableCloudSources, cloudSourceFilter]);

  const viewTracks = useMemo(() => {
    if (viewSlot !== 'cloud') return shownTracks;
    return selectVisibleCloudTracks(shownTracks, {
      hiddenSources: hiddenCloudSources,
      filter: cloudSourceFilter,
    });
  }, [cloudSourceFilter, hiddenCloudSources, shownTracks, viewSlot]);
  // Every user-facing cloud count uses the same visible subset, so rows hidden
  // for an unreachable provider never leak into totals or badges.
  const visibleCloudTrackCount = useMemo(
    () => selectVisibleCloudTracks(slots.cloud.tracks, { hiddenSources: hiddenCloudSources }).length,
    [hiddenCloudSources, slots.cloud.tracks],
  );
  // When the rendered rows differ from the slot, map a rendered index back to
  // the slot index so playback and selection still target the right track.
  const viewIndexById = useMemo(() => {
    if (viewTracks === shownTracks) return null;
    const map = new Map<string, number>();
    shownTracks.forEach((track, index) => {
      if (!map.has(track.id)) map.set(track.id, index);
    });
    return map;
  }, [shownTracks, viewTracks]);
  const selectViewTrack = useCallback((index: number) => {
    if (!viewIndexById) {
      playShownTrack(index);
      return;
    }
    const track = viewTracks[index];
    if (!track) return;
    const realIndex = viewIndexById.get(track.id);
    if (realIndex !== undefined) playShownTrack(realIndex);
  }, [playShownTrack, viewIndexById, viewTracks]);
  const openDriveSettings = useCallback(() => openSettings('cloud', 'gdrive'), [openSettings]);
  const openWebdavSettings = useCallback(() => openSettings('cloud', 'webdav'), [openSettings]);

  // macOS opens the real NSMenu; elsewhere the title renders an in-app dropdown.
  const openNativeCloudSourceMenu = useCallback((position: { x: number; y: number }) => {
    const api = getDesktopAPI();
    if (!api?.showCloudSourceMenu) return;
    void api.showCloudSourceMenu({
      x: position.x,
      y: position.y,
      current: cloudSourceFilter,
      labels: {
        all: t('cloud.filterAll'),
        gdrive: t('cloud.filterDrive'),
        webdav: t('cloud.filterWebdav'),
      },
    }).then(selected => {
      if (selected) setCloudSourceFilter(selected);
    }).catch(error => {
      logger.warn('[Cloud] Native cloud source menu failed:', error);
    });
  }, [cloudSourceFilter, t]);
  const cloudSourceMenu = useMemo(() => ({
    value: cloudSourceFilter,
    availableSources: availableCloudSources,
    onSelect: setCloudSourceFilter,
    ...(getDesktopAPI()?.platform === 'darwin'
      ? { onOpenNativeMenu: openNativeCloudSourceMenu }
      : {}),
  }), [availableCloudSources, cloudSourceFilter, openNativeCloudSourceMenu]);

  const refreshCloudTracks = cloud.refresh;
  const refreshCloud = useCallback(() => {
    void refreshCloudTracks().catch(() => notify(t('settings.nav.cloud'), t('browse.error')));
  }, [refreshCloudTracks, t]);

  const [selectionRequest, setSelectionRequest] = useState(0);
  // Experimental settings can show the first-launch welcome page over a non-empty library.
  const [welcomePreview, setWelcomePreview] = useState(false);
  const selectTracks = useCallback(() => {
    setSelectionRequest(token => token + 1);
  }, []);

  const toggleFocusMode = useCallback(() => {
    setIsFocusMode(current => !current);
  }, [setIsFocusMode]);

  const { activeSlotId, switchViewSlot } = library;
  const switchSource = useCallback((slot: PaletteSourceSlot) => {
    // The cloud view is always reachable: when no provider is configured it
    // shows the connect guide instead of bouncing the user into WebDAV settings.
    handleNavigate(ViewMode.WALL);
    void switchViewSlot(slot);
  }, [handleNavigate, switchViewSlot]);
  const openPlaylist = playlist.open;
  const openPlaylistInfo = useCallback((info: PlaylistInfo) => {
    handleNavigate(ViewMode.WALL);
    void openPlaylist(info.source, info.id, info.name, info.songCount)
      .catch(() => notify(t('playlists.title'), t('browse.error')));
  }, [handleNavigate, openPlaylist, t]);

  // Scroll the wall to the playing track, switching back from search results
  // or over to the source it plays from when the shown list lacks it.
  const currentTrackId = player.currentTrack?.id;
  const locateCurrentTrack = useCallback(() => {
    if (!currentTrackId) return;
    // A source filter could hide the playing row; show everything first.
    setCloudSourceFilter('all');
    if (viewMode !== ViewMode.WALL) handleNavigate(ViewMode.WALL);
    if (shownTracks.some(track => track.id === currentTrackId)) requestLocate();
    else if (activeSlotId !== viewSlot) void switchViewSlot(activeSlotId, { locateCurrentTrack: true });
  }, [activeSlotId, currentTrackId, handleNavigate, requestLocate, shownTracks, switchViewSlot, viewMode, viewSlot]);

  // Switching layout shows the library page right away, even from search results.
  const switchLibraryLayout = useCallback((layout: 'wall' | 'list') => {
    setLibraryLayout(layout);
    if (viewMode !== ViewMode.WALL) handleNavigate(ViewMode.WALL);
  }, [handleNavigate, setLibraryLayout, viewMode]);

  const playAll = useCallback(() => selectViewTrack(0), [selectViewTrack]);
  const shuffleAll = useCallback(() => {
    player.setPlaybackMode('shuffle');
    selectViewTrack(Math.floor(Math.random() * viewTracks.length));
  }, [player, selectViewTrack, viewTracks.length]);

  const canManageShown = viewSlot === 'local' || viewSlot === 'online';
  const hasUnavailableTracks = useMemo(
    () => activeTracks.some(track => track.available === false),
    [activeTracks],
  );
  const commandHandlers = useMemo<AppCommandHandlers>(() => ({
    trackCounts: { local: slots.local.tracks.length, cloud: visibleCloudTrackCount, online: slots.online.tracks.length },
    switchSource,
    openPlaylist: openPlaylistInfo,
    importFiles: importVm.importClick,
    importFolder: importVm.importFolderClick,
    importDisabled: importVm.importDisabled,
    reloadFiles: importVm.reloadFiles,
    hasUnavailableTracks,
    selectTracks: canManageShown && shownTracks.length > 0 ? selectTracks : undefined,
    refreshCloud: viewSlot === 'cloud' ? refreshCloud : undefined,
    playAll: viewTracks.length > 0 ? playAll : undefined,
    shuffleAll: viewTracks.length > 0 ? shuffleAll : undefined,
    locateCurrentTrack: currentTrackId ? locateCurrentTrack : undefined,
    toggleFocusMode,
    togglePlaybackMode: player.togglePlaybackMode,
    toggleMute: player.toggleMute,
    openSettings,
    libraryLayout,
    setLibraryLayout: switchLibraryLayout,
  }), [
    canManageShown, currentTrackId, hasUnavailableTracks, locateCurrentTrack, importVm.importClick, importVm.importFolderClick, importVm.importDisabled, importVm.reloadFiles,
    libraryLayout, openPlaylistInfo, openSettings, switchLibraryLayout, playShownTrack, player, refreshCloud, selectTracks,
    shownTracks.length, slots.local.tracks.length, slots.online.tracks.length, visibleCloudTrackCount,
    switchSource, toggleFocusMode, viewSlot,
  ]);
  const { commands, visiblePlaylists } = useAppCommands(commandHandlers);
  const cloudConfigured = cloud.hasAnySource;
  const switcherItems = useMemo<PlaylistSwitchItem[]>(() => [
    ...(['local', 'cloud', 'online'] as const).filter(slot => slot !== 'cloud' || cloudConfigured).map(slot => ({
      id: `source:${slot}`,
      name: t(`sidebar.${slot}`),
      detail: t('playlistSwitcher.count', {
        // The cloud badge follows the visible subset, not the raw slot.
        count: slot === 'cloud' ? visibleCloudTrackCount : slots[slot].tracks.length,
      }),
      icon: slot === 'local' ? 'hard_drive' : slot === 'cloud' ? 'cloud' : 'history',
      run: () => switchSource(slot),
    })),
    ...visiblePlaylists.map(item => ({
      id: `playlist:${item.source}:${item.id}`,
      name: item.name,
      detail: t('playlistSwitcher.count', { count: item.songCount }),
      icon: 'queue_music',
      coverUrl: item.coverUrl,
      run: () => openPlaylistInfo(item),
    })),
  ], [cloudConfigured, openPlaylistInfo, slots.local.tracks.length, slots.online.tracks.length,
    switchSource, t, visibleCloudTrackCount, visiblePlaylists]);
  // The list's Apple Music-style header: the browsed playlist, or the shown source.
  // The count (and the artwork below) come from the rendered rows, so a hidden
  // provider's cache never inflates the cloud total.
  const listCollection = useMemo<LibraryCollection>(() => {
    if (viewSlot !== 'playlist') {
      return { title: t(`sidebar.${viewSlot}`), coverUrl: null, trackCount: viewTracks.length };
    }
    const shownPlaylist = visiblePlaylists.find(entry => entry.id === playlistState.playlistId && entry.source === playlistState.source);
    return {
      title: playlistState.title ?? shownPlaylist?.name ?? t('playlists.title'),
      coverUrl: shownPlaylist?.coverUrl ? toCoverThumb(shownPlaylist.coverUrl, 400) ?? null : null,
      trackCount: Math.max(playlistState.totalTrackCount ?? 0, viewTracks.length),
    };
  }, [playlistState.playlistId, playlistState.source, playlistState.title, playlistState.totalTrackCount,
    t, viewSlot, viewTracks.length, visiblePlaylists]);
  const paletteLibrary = useMemo<PaletteLibrarySources>(() => ({
    localTracks: slots.local.tracks,
    cloudTracks: slots.cloud.tracks,
    playlists: visiblePlaylists,
    playTrack: online.navigateToTrack,
    playOnlineSong: online.playSong,
    addOnlineSong: online.addSong,
    downloadOnlineSong: (song, source, quality) => { void online.download(song, quality, source); },
    openPlaylist: openPlaylistInfo,
  }), [online.addSong, online.download, online.navigateToTrack, online.playSong, openPlaylistInfo, slots.cloud.tracks, slots.local.tracks, visiblePlaylists]);

  return (
    <>
      {audioElement}
      <div className={`app-background ${libraryLayout === 'wall' ? 'app-wall-background' : 'app-library-background'} flex h-screen w-screen overflow-hidden font-sans relative${isLinux ? ' rounded-lg' : ''}`}>
        <TitleBar
          isFocusMode={isFocusMode}
          onToggleFocusMode={toggleFocusMode}
        />
        <main className="flex-1 min-w-0 flex flex-col relative overflow-hidden">
          <input
            type="file"
            ref={importVm.fileInputRef}
            multiple
            accept={IMPORTABLE_AUDIO_ACCEPT}
            className="hidden"
            onChange={importVm.onFileInputChange}
          />
          <div ref={pageContentRef} className="flex-1 overflow-hidden">
            <div ref={libraryContentRef} className="h-full">
              {libraryLayout === 'list' ? (
                <div className="h-full">
                  <LibraryView
                    tracks={viewTracks}
                    {...(player.currentTrack?.id != null && { currentTrackId: player.currentTrack.id })}
                    nowPlayingAnimated={player.isPlaying && !isFocusMode && windowVisible}
                    collection={listCollection}
                    onTrackSelect={selectViewTrack}
                    onRemoveTrack={library.removeTrack}
                    onRemoveMultipleTracks={library.removeTracks}
                    onImportClick={importVm.importClick}
                    importDisabled={importVm.importDisabled}
                    onOpenSettings={() => openSettings('cloud')}
                    onDropFiles={importVm.dropFiles}
                    onDropFilePaths={importVm.dropFilePaths}
                    onReorderTracks={library.reorder}
                    onUpdateTrack={library.updateTrack}
                    onDownloadTrack={online.downloadTrack}
                    isFocusMode={isFocusMode}
                    onScrollPositionChange={handleLibraryScrollPositionChange}
                    autoLocateToken={autoLocateToken}
                    locateRequest={locateRequest}
                    onLocateRequestHandled={handleLocateRequestHandled}
                    importProgress={importVm.importProgress}
                    onSwitchSlot={library.switchViewSlot}
                    pendingLocateSlot={pendingSlotLocate?.slot}
                    pendingLocateToken={pendingSlotLocate?.token}
                    onPendingLocatePrepared={handleSlotLocatePrepared}
                    onSlotContentReady={handleSlotContentReady}
                    onCategoryChange={handleCategoryChange}
                    cloudLoadProgress={cloud.loadProgress}
                    onRefreshCloud={refreshCloudTracks}
                    cloudConfigured={cloud.hasConfiguredSource}
                    onConfigureDrive={openDriveSettings}
                    onConfigureWebdav={openWebdavSettings}
                    {...(viewSlot === 'cloud' ? { cloudSourceMenu } : {})}
                    {...(viewSlot === 'playlist' ? { onLoadMorePlaylist: playlist.loadMore } : {})}
                    playlistLoading={viewSlot === 'playlist' && playlistState.isLoading}
                    playlistHasMore={viewSlot === 'playlist' && playlistState.hasMore}
                    playlistLoadError={viewSlot === 'playlist' ? playlistState.error : null}
                  />
                </div>
              ) : (
                  <LibraryWallView
                    downloadProgress={online.progress}
                    tracks={viewTracks}
                    sourceKey={librarySourceKey}
                    dataSource={library.viewSlot}
                    currentTrackId={player.currentTrack?.id}
                    // FocusMode covers the wall, so its glow rests there; so does a hidden window.
                    nowPlayingAnimated={player.isPlaying && !isFocusMode && windowVisible}
                    onTrackSelect={playShownTrack}
                    onRemoveTrack={library.removeTrack}
                    onRemoveMultipleTracks={library.removeTracks}
                    onUpdateTrack={library.updateTrack}
                    onDownloadTrack={online.downloadTrack}
                    onSwapTracks={library.swap}
                    playlistLoading={viewSlot === 'playlist' && playlistState.isLoading}
                    playlistHasMore={viewSlot === 'playlist' && playlistState.hasMore}
                    playlistLoadError={viewSlot === 'playlist' ? playlistState.error : null}
                    onLoadMorePlaylist={viewSlot === 'playlist' ? playlist.loadMore : undefined}
                    pendingLocateSlot={pendingSlotLocate?.slot}
                    pendingLocateToken={pendingSlotLocate?.token}
                    onPendingLocatePrepared={handleSlotLocatePrepared}
                    autoLocateToken={autoLocateToken}
                    locateRequest={locateRequest}
                    onLocateRequestHandled={handleLocateRequestHandled}
                    savedScrollPosition={slots[viewSlot].scrollPosition}
                    onScrollPositionChange={handleLibraryScrollPositionChange}
                    importDisabled={importVm.importDisabled}
                    onImportClick={importVm.importClick}
                    onImportFolderClick={importVm.importFolderClick}
                    onDropFiles={importVm.dropFiles}
                    onDropFilePaths={importVm.dropFilePaths}
                    importProgress={importVm.importProgress}
                    loadProgress={cloud.loadProgress}
                    cloudConfigured={cloud.hasConfiguredSource}
                    onConfigureDrive={openDriveSettings}
                    onConfigureWebdav={openWebdavSettings}
                    selectionRequest={selectionRequest}
                  />
              )}
            </div>
          </div>
          <DownloadStatusPill progress={online.progress} />
          <Controls
            track={player.currentTrack}
            isPlaying={player.isPlaying}
            currentTime={player.currentTime}
            volume={player.volume}
            onTogglePlay={player.togglePlay}
            onSkipNext={player.next}
            onSkipPrev={player.previous}
            onSeek={player.seek}
            onVolumeChange={player.changeVolume}
            onToggleMute={player.toggleMute}
            playbackMode={player.playbackMode}
            onTogglePlaybackMode={player.togglePlaybackMode}
            onToggleFocus={toggleFocusMode}
            isFocusMode={isFocusMode}
            floating={floatingPanel}
          />
        </main>
        {settingsSection
          ? <SettingsSurface initialSection={settingsSection} initialBlock={settingsBlock} onClose={closeSettings}
            onPreviewWelcome={() => setWelcomePreview(true)} />
          : <NativeSettingsPrewarm />}
        {welcomePreview && <WelcomePreview onClose={() => setWelcomePreview(false)} onImport={importVm.importClick} onImportFolder={importVm.importFolderClick} />}
        <FocusMode
          track={player.currentTrack}
          isVisible={isFocusMode}
          currentTime={player.currentTime}
          isPlaying={player.isPlaying}
          onTogglePlay={player.togglePlay}
          onSkipNext={player.next}
          onSkipPrev={player.previous}
          onSeek={player.seek}
          volume={player.volume}
          onVolumeChange={player.changeVolume}
          onToggleMute={player.toggleMute}
          playbackMode={player.playbackMode}
          onTogglePlaybackMode={player.togglePlaybackMode}
          onToggleFocus={toggleFocusMode}
          getCurrentPlaybackTime={player.getCurrentPlaybackTime}
        />
      </div>
      <CommandPalette commands={commands} library={paletteLibrary} />
      <PlaylistSwitcher items={switcherItems} activeId={viewSlot === 'playlist' ? librarySourceKey : `source:${viewSlot}`} />
    </>
  );
};

export default AppShell;

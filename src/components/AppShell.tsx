import React, { type ReactElement, useCallback, useEffect, useMemo, useState } from 'react';
import { SlotId, ViewMode } from '../types';
import { useLibraryState } from '../stores/libraryState';
import type { PlaylistInfo } from '../services/online/onlineMusicProvider';
import TitleBar from './TitleBar';
import Controls from './Controls';
import FocusMode from './focus-mode/FocusMode';
import LibraryWallView from './library/LibraryWallView';
import LibraryView from './library/LibraryView';
import { useLibraryLayoutTransition } from './library/useLibraryLayoutTransition';
import type { LibraryCollection } from './library/LibraryCollectionHeader';
import { realCoverUrl, resolveCloudSourceIconUrl, toCoverThumb } from '../services/covers/coverUrl';
import WelcomePreview from './wall/WelcomePreview';
import SettingsSurface, { NativeSettingsPrewarm } from './settings/SettingsSurface';
import CommandPalette from './palette/CommandPalette';
import PlaylistSwitcher from './playlist-switcher/PlaylistSwitcher';
import type { CloudSourceId } from '../shared/cloudSources';
import { getHiddenCloudSources, selectVisibleCloudTracks } from '../services/cloud/cloudSourceHealth';
import { useCloudSourceHealthState } from '../hooks/useCloudSourceHealth';
import type { PlaylistSwitchItem } from './playlist-switcher/types';
import type { PaletteLibrarySources } from './palette/usePaletteItems';
import { getDesktopAPI } from '../services/desktopAdapter';
import { useAppCommands, type AppCommandHandlers } from '../commands/useAppCommands';
import type { CloudSourceEntry, PaletteSourceSlot } from '../commands/buildAppCommands';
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
  toggleLibraryLayoutRef?: React.RefObject<(() => void) | null>;
  // The list view reports its own entrance, scroll offset and category.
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
  toggleLibraryLayoutRef,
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
  // ---- Cloud sources ------------------------------------------------------
  // Each configured cloud provider (123Pan / Google Drive) is presented as its
  // own independent list across the switcher, palette and library views.
  const [activeCloudSource, setActiveCloudSource] = useState<CloudSourceId>('webdav');
  const configuredCloudSources = useMemo<CloudSourceId[]>(() => {
    const list: CloudSourceId[] = [];
    if (cloud.sources.webdavConfigured) list.push('webdav');
    if (cloud.sources.driveReady) list.push('gdrive');
    return list;
  }, [cloud.sources.driveReady, cloud.sources.webdavConfigured]);

  const cloudHealth = useCloudSourceHealthState();
  const hiddenCloudSources = useMemo<ReadonlySet<CloudSourceId>>(
    () => getHiddenCloudSources(cloudHealth, cloud.sources),
    [cloud.sources, cloudHealth],
  );

  // One visible cloud list drives the view, the header count, badges and the
  // command palette: rows of an unreachable/unconfigured provider never leak.
  const visibleCloudTracks = useMemo(
    () => selectVisibleCloudTracks(slots.cloud.tracks, { hiddenSources: hiddenCloudSources }),
    [hiddenCloudSources, slots.cloud.tracks],
  );
  const webdavTracks = useMemo(
    () => visibleCloudTracks.filter(track => track.source !== 'gdrive'),
    [visibleCloudTracks],
  );
  const gdriveTracks = useMemo(
    () => visibleCloudTracks.filter(track => track.source === 'gdrive'),
    [visibleCloudTracks],
  );

  // Identity of the shown list, used to restore the wall’s scroll position.
  const librarySourceKey = viewSlot === 'playlist' && playlistState.playlistId
    ? `playlist:${playlistState.source}:${playlistState.playlistId}`
    : viewSlot === 'cloud'
      ? `cloud:${activeCloudSource}`
      : viewSlot;

  const viewTracks = useMemo(() => {
    if (viewSlot !== 'cloud') return shownTracks;
    return activeCloudSource === 'gdrive' ? gdriveTracks : webdavTracks;
  }, [activeCloudSource, gdriveTracks, shownTracks, viewSlot, webdavTracks]);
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
  const openActiveCloudSettings = useCallback(() => openSettings('cloud', activeCloudSource), [activeCloudSource, openSettings]);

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
  // Keep the active cloud provider aligned with configured sources; if no cloud
  // provider is configured, leave the cloud slot rather than showing an empty guide.
  useEffect(() => {
    if (configuredCloudSources.length > 0) {
      if (!configuredCloudSources.includes(activeCloudSource)) {
        setActiveCloudSource(configuredCloudSources[0]!);
      }
      return;
    }
    if (viewSlot === 'cloud' && cloud.sources.initialized) {
      void switchViewSlot('local');
    }
  }, [activeCloudSource, cloud.sources.initialized, configuredCloudSources, switchViewSlot, viewSlot]);

  const switchSource = useCallback((slot: PaletteSourceSlot) => {
    handleNavigate(ViewMode.WALL);
    void switchViewSlot(slot);
  }, [handleNavigate, switchViewSlot]);
  const switchCloudSource = useCallback((source: CloudSourceId) => {
    setActiveCloudSource(source);
    handleNavigate(ViewMode.WALL);
    void switchViewSlot('cloud');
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
  const currentTrackSource = player.currentTrack?.source;
  const locateCurrentTrack = useCallback(() => {
    if (!currentTrackId) return;
    if (viewMode !== ViewMode.WALL) handleNavigate(ViewMode.WALL);
    if (viewTracks.some(track => track.id === currentTrackId)) {
      requestLocate();
      return;
    }
    if (activeSlotId === 'cloud') {
      const targetCloudSource: CloudSourceId = currentTrackSource === 'gdrive' ? 'gdrive' : 'webdav';
      setActiveCloudSource(targetCloudSource);
      if (viewSlot === 'cloud') requestLocate();
      else void switchViewSlot('cloud', { locateCurrentTrack: true });
      return;
    }
    if (activeSlotId !== viewSlot) void switchViewSlot(activeSlotId, { locateCurrentTrack: true });
  }, [activeSlotId, currentTrackId, currentTrackSource, handleNavigate, requestLocate, switchViewSlot, viewMode, viewSlot, viewTracks]);

  const { prepare: prepareLayout, listPositioned, anchor } = useLibraryLayoutTransition(
    libraryContentRef, libraryLayout, librarySourceKey,
    windowVisible && !isFocusMode && !settingsSection && viewMode === ViewMode.WALL && !pendingSlotLocate,
  );

  // Switching layout shows the library page right away, even from search results.
  const switchLibraryLayout = useCallback((layout: 'wall' | 'list') => {
    prepareLayout(layout);
    setLibraryLayout(layout);
    if (viewMode !== ViewMode.WALL || isFocusMode || settingsSection) handleNavigate(ViewMode.WALL);
  }, [handleNavigate, isFocusMode, prepareLayout, setLibraryLayout, settingsSection, viewMode]);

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
  const cloudSourceEntries = useMemo<CloudSourceEntry[]>(() => configuredCloudSources.map(source => (
    source === 'gdrive'
      ? { id: 'gdrive', title: t('settingsDialog.gdriveTitle'), trackCount: gdriveTracks.length, keywords: ['cloud', 'gdrive', 'google drive', 'drive'], coverUrl: resolveCloudSourceIconUrl('gdrive') }
      : { id: 'webdav', title: t('settingsDialog.webdavTitle'), trackCount: webdavTracks.length, keywords: ['cloud', 'webdav', '123pan'], coverUrl: resolveCloudSourceIconUrl('webdav') }
  )), [configuredCloudSources, gdriveTracks.length, t, webdavTracks.length]);

  const commandHandlers = useMemo<AppCommandHandlers>(() => ({
    trackCounts: { local: slots.local.tracks.length, online: slots.online.tracks.length },
    switchSource,
    cloudSources: cloudSourceEntries,
    switchCloudSource,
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
    toggleWindowOrientation: getDesktopAPI()?.toggleWindowOrientation
      ? () => getDesktopAPI()?.toggleWindowOrientation?.() : undefined,
    togglePlaybackMode: player.togglePlaybackMode,
    toggleMute: player.toggleMute,
    openSettings,
    libraryLayout,
    setLibraryLayout: switchLibraryLayout,
  }), [
    canManageShown, cloudSourceEntries, currentTrackId, hasUnavailableTracks, locateCurrentTrack, importVm.importClick, importVm.importFolderClick, importVm.importDisabled, importVm.reloadFiles,
    libraryLayout, openPlaylistInfo, openSettings, switchLibraryLayout, playAll, shuffleAll, player, refreshCloud, selectTracks,
    shownTracks.length, slots.local.tracks.length, slots.online.tracks.length,
    switchCloudSource, switchSource, toggleFocusMode, viewSlot, viewTracks.length,
  ]);
  const { commands, visiblePlaylists } = useAppCommands(commandHandlers);
  React.useImperativeHandle(toggleLibraryLayoutRef, () => () => {
    void commands.find(command => command.shortcut === 'toggleLibraryLayout')?.run?.();
  }, [commands]);
  const switcherItems = useMemo<PlaylistSwitchItem[]>(() => [
    {
      id: 'source:local',
      name: t('sidebar.local'),
      detail: t('playlistSwitcher.count', { count: slots.local.tracks.length }),
      icon: 'hard_drive',
      run: () => switchSource('local'),
    },
    ...cloudSourceEntries.map(entry => ({
      id: `cloud:${entry.id}`,
      name: entry.title,
      detail: t('playlistSwitcher.count', { count: entry.trackCount }),
      icon: 'cloud',
      ...(entry.coverUrl ? { coverUrl: entry.coverUrl } : {}),
      run: () => switchCloudSource(entry.id),
    })),
    {
      id: 'source:online',
      name: t('sidebar.online'),
      detail: t('playlistSwitcher.count', { count: slots.online.tracks.length }),
      icon: 'history',
      run: () => switchSource('online'),
    },
    ...visiblePlaylists.map(item => ({
      id: `playlist:${item.source}:${item.id}`,
      name: item.name,
      detail: t('playlistSwitcher.count', { count: item.songCount }),
      icon: 'queue_music',
      coverUrl: item.coverUrl,
      run: () => openPlaylistInfo(item),
    })),
  ], [cloudSourceEntries, openPlaylistInfo, slots.local.tracks.length, slots.online.tracks.length,
    switchCloudSource, switchSource, t, visiblePlaylists]);
  const switcher = useMemo(() => ({
    items: switcherItems,
    activeId: viewSlot === 'playlist' || viewSlot === 'cloud' ? librarySourceKey : `source:${viewSlot}`,
  }), [librarySourceKey, switcherItems, viewSlot]);
  // The sidebar and portrait menu share artwork. Keep the keyboard switcher's source symbols.
  const listSwitcher = useMemo(() => {
    if (libraryLayout !== 'list') return switcher;
    return {
      ...switcher,
      items: switcher.items.map(item => {
        const slot = item.id === 'source:local' ? slots.local : item.id === 'source:online' ? slots.online : null;
        if (!slot) return item;
        const coverUrl = slot.tracks.find(track => realCoverUrl(track.coverUrl))?.coverUrl;
        return { ...item, coverUrl };
      }),
    };
  }, [libraryLayout, switcher, slots.local.tracks, slots.online.tracks]);
  // The list's Apple Music-style header: the browsed playlist, or the shown source.
  // The count (and the artwork below) come from the rendered rows, so a hidden
  // provider's cache never inflates the cloud total.
  const listCollection = useMemo<LibraryCollection>(() => {
    if (viewSlot === 'cloud') {
      const title = activeCloudSource === 'gdrive' ? t('settingsDialog.gdriveTitle') : t('settingsDialog.webdavTitle');
      return { title, coverUrl: null, trackCount: viewTracks.length };
    }
    if (viewSlot !== 'playlist') {
      return { title: t(`sidebar.${viewSlot}`), coverUrl: null, trackCount: viewTracks.length };
    }
    const shownPlaylist = visiblePlaylists.find(entry => entry.id === playlistState.playlistId && entry.source === playlistState.source);
    return {
      title: playlistState.title ?? shownPlaylist?.name ?? t('playlists.title'),
      coverUrl: shownPlaylist?.coverUrl ? toCoverThumb(shownPlaylist.coverUrl, 400) ?? null : null,
      trackCount: Math.max(playlistState.totalTrackCount ?? 0, viewTracks.length),
    };
  }, [activeCloudSource, playlistState.playlistId, playlistState.source, playlistState.title, playlistState.totalTrackCount,
    t, viewSlot, viewTracks.length, visiblePlaylists]);
  const navigateToTrack = useCallback((track: typeof slots.local.tracks[number]) => {
    if (track.source === 'gdrive' || track.source === 'webdav') {
      setActiveCloudSource(track.source);
    }
    online.navigateToTrack(track);
  }, [online]);
  const paletteLibrary = useMemo<PaletteLibrarySources>(() => ({
    localTracks: slots.local.tracks,
    // The palette searches, pages, covers and plays exactly what the list shows;
    // a hidden offline provider's rows are not searchable or playable here.
    cloudTracks: visibleCloudTracks,
    playlists: visiblePlaylists,
    playTrack: navigateToTrack,
    playOnlineSong: online.playSong,
    addOnlineSong: online.addSong,
    downloadOnlineSong: (song, source, quality) => { void online.download(song, quality, source); },
    openPlaylist: openPlaylistInfo,
  }), [navigateToTrack, online.addSong, online.download, online.playSong, openPlaylistInfo, slots.local.tracks, visibleCloudTracks, visiblePlaylists]);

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
          <div ref={pageContentRef} className="relative flex-1 overflow-hidden">
            <div ref={libraryContentRef} className="relative h-full">
              {libraryLayout === 'list' ? (
                <div className="h-full">
                  <LibraryView
                    tracks={viewTracks}
                    downloadProgress={online.progress}
                    onInitialPositionReady={listPositioned}
                    initialLayoutTrackId={anchor}
                    {...(player.currentTrack?.id != null && { currentTrackId: player.currentTrack.id })}
                    nowPlayingAnimated={player.isPlaying && !isFocusMode && windowVisible}
                    collection={listCollection}
                    switcher={listSwitcher}
                    onTrackSelect={selectViewTrack}
                    onRemoveTrack={library.removeTrack}
                    onRemoveMultipleTracks={library.removeTracks}
                    onImportClick={importVm.importClick}
                    onImportFolderClick={importVm.importFolderClick}
                    importDisabled={importVm.importDisabled}
                    onOpenSettings={openActiveCloudSettings}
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
                    {...(viewSlot === 'playlist' ? { onLoadMorePlaylist: playlist.loadMore } : {})}
                    playlistLoading={viewSlot === 'playlist' && playlistState.isLoading}
                    playlistHasMore={viewSlot === 'playlist' && playlistState.hasMore}
                    playlistLoadError={viewSlot === 'playlist' ? playlistState.error : null}
                  />
                </div>
              ) : (
                  <LibraryWallView
                    initialLayoutTrackId={anchor}
                    downloadProgress={online.progress}
                    tracks={viewTracks}
                    sourceKey={librarySourceKey}
                    dataSource={library.viewSlot}
                    currentTrackId={player.currentTrack?.id}
                    // FocusMode covers the wall, so its glow rests there; so does a hidden window.
                    nowPlayingAnimated={player.isPlaying && !isFocusMode && windowVisible}
                    onTrackSelect={selectViewTrack}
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
                    onRefreshCloud={refreshCloudTracks}
                    onOpenSettings={openActiveCloudSettings}
                    selectionRequest={selectionRequest}
                  />
              )}
            </div>
          </div>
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
      <PlaylistSwitcher {...switcher} />
    </>
  );
};

export default AppShell;

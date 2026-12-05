import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import type { SlotId, Track } from '../../types';
import { getDesktopAPI } from '../../services/desktopAdapter';
import { commandPalette } from '../../hooks/useCommandPalette';
import { useCurrentTheme } from '../settings/shared';
import PosterWall from '../wall/PosterWall';
import TrackMenu from '../TrackMenu';
import ConfirmDialog from '../ConfirmDialog';
import MetadataEditorPopup from '../MetadataEditorPopup';
import type { TrackDownloadQuality } from '../../domain/trackMenuItems';
import { useLibraryTrackActions } from '../../hooks/useLibraryTrackActions';
import { useLibraryFileDrop } from '../../hooks/useLibraryFileDrop';
import { FLOATING_PLAYER_BOTTOM_INSET } from '../../constants/playerLayout';
import WallSelectionBar from '../wall/WallSelectionBar';
import WallStatusPill from '../wall/WallStatusPill';
import WallWelcome from '../wall/WallWelcome';
import WallCloudGuide from '../wall/WallCloudGuide';
import LibraryEmptyState, { getShortcutCaps, type EmptyStateAction } from './LibraryEmptyState';
import type { OnlineProgress } from '../../types/onlineProgress';

type Progress = { loaded: number; total: number } | null | undefined;


interface LibraryWallViewProps {
  downloadProgress?: OnlineProgress;
  tracks: Track[];
  /** Identity of the shown source; a change plays the wall's switch animation. */
  sourceKey: string;
  dataSource: SlotId;
  currentTrackId?: string | undefined;
  /** The playing tile's glow moves with the music; false lets it rest. */
  nowPlayingAnimated?: boolean;
  onTrackSelect: (index: number) => void;
  onRemoveTrack: (trackId: string) => void | Promise<void>;
  onRemoveMultipleTracks?: ((trackIds: string[]) => void | Promise<void>) | undefined;
  onUpdateTrack?: ((track: Track) => void) | undefined;
  onDownloadTrack?: ((track: Track, quality: TrackDownloadQuality) => void) | undefined;
  playlistLoading?: boolean;
  playlistHasMore?: boolean;
  playlistLoadError?: string | null;
  onLoadMorePlaylist?: (() => void | Promise<void>) | undefined;
  pendingLocateSlot?: SlotId | undefined;
  pendingLocateToken?: number | undefined;
  onPendingLocatePrepared?: ((token: number) => void) | undefined;
  /** Bumped on every track switch; the wall follows the playing tile out of view. */
  autoLocateToken?: number;
  /** This source's saved scroll offset and its reporter (not used for playlists). */
  savedScrollPosition?: number | undefined;
  onScrollPositionChange?: ((position: number) => void) | undefined;
  /** Pending palette "locate now playing" request, and its acknowledgement. */
  locateRequest?: number | null | undefined;
  onLocateRequestHandled?: ((token: number) => void) | undefined;
  /** Drag-to-swap; only offered for lists the library manages. */
  onSwapTracks?: ((firstIndex: number, secondIndex: number) => void) | undefined;
  importDisabled?: boolean;
  onImportClick?: (() => void) | undefined;
  onImportFolderClick?: (() => void) | undefined;
  onDropFiles?: ((files: File[]) => void) | undefined;
  onDropFilePaths?: ((filePaths: { path: string; name: string }[]) => void) | undefined;
  importProgress?: Progress;
  /** Cloud metadata loading progress. */
  loadProgress?: Progress;
  /** Refreshes configured cloud sources; shown in the configured-but-empty cloud state. */
  onRefreshCloud?: (() => Promise<void>) | undefined;
  /** Opens cloud settings; shown in the configured-but-empty cloud state. */
  onOpenSettings?: (() => void) | undefined;
  /** A cloud provider is ready; false shows the connect guide instead of "no tracks". */
  cloudConfigured?: boolean;
  /** Opens the settings sheet on the Google Drive card. */
  onConfigureDrive?: (() => void) | undefined;
  /** Opens the settings sheet on the WebDAV card. */
  onConfigureWebdav?: (() => void) | undefined;
  /** Bumped by the palette's "select" command to enter multi-select. */
  selectionRequest?: number | undefined;
}

/**
 * Full-window poster-wall presentation of a library source. The wall is a
 * song list: clicking plays in place. Mutations use the list's callbacks.
 */
const LibraryWallView: React.FC<LibraryWallViewProps> = ({
  tracks, sourceKey, dataSource, currentTrackId, nowPlayingAnimated = false, onTrackSelect, downloadProgress,
  onRemoveTrack, onRemoveMultipleTracks, onUpdateTrack, onDownloadTrack,
  playlistLoading = false, playlistHasMore = false, playlistLoadError = null, onLoadMorePlaylist,
  pendingLocateSlot, pendingLocateToken, onPendingLocatePrepared, autoLocateToken, locateRequest, onLocateRequestHandled,
  savedScrollPosition, onScrollPositionChange,
  onSwapTracks, importDisabled = true, onImportClick, onImportFolderClick, onDropFiles, onDropFilePaths,
  importProgress, loadProgress, onRefreshCloud, onOpenSettings, selectionRequest,
  cloudConfigured = true, onConfigureDrive, onConfigureWebdav,
}) => {
  const { t } = useTranslation();
  const { colors } = useCurrentTheme();
  const desktop = getDesktopAPI();
  const floatingPlayer = desktop?.platform === 'darwin' || desktop?.platform === 'win32';
  const bottomInset = floatingPlayer ? FLOATING_PLAYER_BOTTOM_INSET : 24;
  const [isRefreshing, setIsRefreshing] = useState(false);
  const handleRefreshCloud = useCallback(async () => {
    if (!onRefreshCloud || isRefreshing) return;
    setIsRefreshing(true);
    try {
      await onRefreshCloud();
    } finally {
      setIsRefreshing(false);
    }
  }, [isRefreshing, onRefreshCloud]);

  const actions = useLibraryTrackActions({
    tracks,
    listedTracks: tracks,
    dataSource,
    filterType: 'default',
    categorySelection: null,
    onRemoveTrack,
    onRemoveMultipleTracks,
    onUpdateTrack,
    onDownloadTrack,
  });

  const { menuItemsFor, startSelection } = actions;
  const hasMenu = useCallback((track: Track) => menuItemsFor(track).length > 0, [menuItemsFor]);

  // Library sources reopen where they were left. The playlist slot is shared
  // by every browsed playlist, so a playlist always opens at the top.
  const rememberScroll = dataSource === 'playlist'
    ? {}
    : { restoreScrollTop: savedScrollPosition, onScrollPositionChange };

  // A source switch made to locate jumps there; a palette request scrolls smoothly.
  const slotLocateToken = pendingLocateSlot === dataSource ? pendingLocateToken : undefined;
  const wallLocateRequest = useMemo(() => {
    if (slotLocateToken != null) return { token: slotLocateToken, smooth: false };
    return locateRequest != null ? { token: locateRequest, smooth: true } : undefined;
  }, [locateRequest, slotLocateToken]);
  // The wall only ever holds the request above, so its kind decides the ack.
  const handleWallLocateHandled = useCallback((token: number) => {
    if (slotLocateToken != null) onPendingLocatePrepared?.(token);
    else onLocateRequestHandled?.(token);
  }, [onLocateRequestHandled, onPendingLocatePrepared, slotLocateToken]);

  const loadMore = useCallback(() => { void onLoadMorePlaylist?.(); }, [onLoadMorePlaylist]);

  // Only lists the library manages can be selected or rearranged.
  const canManage = dataSource === 'local' || dataSource === 'online';
  const handledSelectionRequest = useRef(selectionRequest);
  useEffect(() => {
    if (selectionRequest === handledSelectionRequest.current) return;
    handledSelectionRequest.current = selectionRequest;
    if (canManage && tracks.length > 0) startSelection();
  }, [canManage, selectionRequest, startSelection, tracks.length]);

  const toggleSelect = useCallback((track: Track) => actions.toggleSelectOne(track.id), [actions.toggleSelectOne]);
  const swap = useCallback((first: number, second: number) => onSwapTracks?.(first, second), [onSwapTracks]);

  const fileDrop = useLibraryFileDrop({ importDisabled: importDisabled || dataSource !== 'local', onDropFiles, onDropFilePaths });
  const progress = importProgress ?? (dataSource === 'cloud' ? loadProgress : null);
  const progressLabel = importProgress
    ? `${t('library.importing')} ${importProgress.loaded}/${importProgress.total}`
    : progress ? `${t('library.loadingMetadata')} ${progress.loaded}/${progress.total}` : '';
  const isLoadingEmpty = progress != null && tracks.length === 0;

  // Unified empty states for every slot, shared with the traditional list view.
  const cloudEmptyActions: EmptyStateAction[] = [];
  if (onRefreshCloud) {
    cloudEmptyActions.push({
      label: t('library.refresh'),
      icon: 'refresh',
      variant: 'primary',
      busy: isRefreshing,
      onClick: () => { void handleRefreshCloud(); },
    });
  }
  if (onOpenSettings) {
    cloudEmptyActions.push({
      label: t('browse.openSettings'),
      icon: 'settings',
      variant: 'secondary',
      onClick: onOpenSettings,
    });
  }
  const searchCaps = getShortcutCaps('toggleCommandPalette', t('welcome.space'));
  const emptyContent = dataSource === 'local'
    ? (
      <WallWelcome
        onImport={onImportClick}
        onImportFolder={onImportFolderClick}
        importDisabled={importDisabled}
      />
    )
    : dataSource === 'cloud'
      ? !cloudConfigured
        ? <WallCloudGuide onConfigureDrive={onConfigureDrive} onConfigureWebdav={onConfigureWebdav} />
        : (
          <LibraryEmptyState
            icon="cloud_off"
            eyebrow={t('cloud.guideEyebrow')}
            title={t('library.noCloudTracks')}
            description={t('library.cloudEmptyHint')}
            actions={cloudEmptyActions}
            testId="wall-cloud-empty"
          />
        )
      : dataSource === 'online'
        ? (
          <LibraryEmptyState
            icon="history"
            eyebrow={t('library.onlineEyebrow')}
            title={t('library.noOnlineTracks')}
            description={t('library.onlineQueueEmptyHint')}
            actions={[{
              label: t('library.openSearch'),
              icon: 'search',
              variant: 'secondary',
              onClick: () => commandPalette.open('library'),
              shortcutCaps: searchCaps,
            }]}
            testId="wall-online-empty"
          />
        )
        : (
          <LibraryEmptyState
            compact
            icon="queue_music"
            title={t('library.noPlaylistTracks')}
            testId="wall-playlist-empty"
          />
        );
  const emptyLabel = dataSource === 'online'
    ? t('library.noOnlineTracks')
    : dataSource === 'cloud'
      ? t('library.noCloudTracks')
      : dataSource === 'playlist'
        ? t('library.noPlaylistTracks')
        : t('library.noTracksImported');

  return (
    <div
      className="library-wall-view relative flex h-full w-full flex-col"
      onDragOver={fileDrop.handleDragOver}
      onDragLeave={fileDrop.handleDragLeave}
      onDrop={event => { void fileDrop.handleDrop(event); }}
    >
      <PosterWall
        downloadProgress={downloadProgress}
        tracks={tracks}
        sourceKey={sourceKey}
        currentTrackId={currentTrackId}
        nowPlayingAnimated={nowPlayingAnimated}
        loading={playlistLoading || isLoadingEmpty}
        emptyLabel={emptyLabel}
        loadingLabel={t('common.loading')}
        hasMore={playlistHasMore}
        loadError={playlistLoadError !== null}
        onLoadMore={onLoadMorePlaylist ? loadMore : undefined}
        onTrackSelect={onTrackSelect}
        hasMenu={hasMenu}
        onOpenMenu={actions.openTrackMenu}
        emptyContent={emptyContent}
        selecting={actions.isSelecting}
        selectedIds={actions.selectedIds}
        onToggleSelect={toggleSelect}
        onSwap={canManage && onSwapTracks ? swap : undefined}
        autoLocateToken={autoLocateToken}
        locateRequest={wallLocateRequest}
        onLocateRequestHandled={handleWallLocateHandled}
        bottomInset={bottomInset}
        {...rememberScroll}
      />

      {progress && <WallStatusPill label={progressLabel} progress={progress.total > 0 ? progress.loaded / progress.total : undefined} />}

      {fileDrop.isDragging && (
        <div className="wall-drop-overlay" aria-hidden="true">
          <span className="material-symbols-rounded">upload_file</span>
          <p className="wall-drop-overlay__title">{t('library.dropFiles')}</p>
          <p className="wall-drop-overlay__hint">{t('library.supportFormats')}</p>
        </div>
      )}

      {actions.isSelecting && (
        <WallSelectionBar
          count={actions.selectedIds.size}
          total={tracks.length}
          bottom={bottomInset + 16}
          onToggleAll={actions.toggleSelectAll}
          onRemove={actions.requestBatchDelete}
          onDone={actions.finishSelection}
        />
      )}

      {actions.trackMenu && actions.menuTrack && !actions.isSelecting && (
        <TrackMenu
          position={actions.trackMenu}
          colors={colors}
          items={menuItemsFor(actions.menuTrack)}
          onClose={actions.closeTrackMenu}
          onAction={id => actions.handleTrackMenuAction(actions.menuTrack!, id)}
        />
      )}

      <ConfirmDialog
        isOpen={actions.deleteConfirm !== null}
        title={t('library.removeConfirmTitle')}
        message={actions.deleteConfirm === 'batch'
          ? t('library.removeSelectedConfirmMessage', { count: actions.selectedIds.size })
          : t('library.removeConfirmMessage')}
        confirmLabel={t('library.remove')}
        busy={actions.isRemoving}
        error={actions.removalError ? t('library.removalFailed') : null}
        onConfirm={actions.confirmDelete}
        onCancel={actions.cancelDelete}
      />

      {actions.editingTrack && (
        <MetadataEditorPopup
          track={actions.editingTrack}
          isOpen={actions.isMetadataEditorOpen}
          onUpdateTrack={updated => onUpdateTrack?.(updated)}
          onClose={actions.closeMetadataEditor}
          onExited={actions.clearEditingTrack}
        />
      )}

      {dataSource === 'playlist' && playlistLoadError && (
        <p role="alert" className="absolute left-1/2 -translate-x-1/2 r-control px-3 py-2 text-xs shadow-lg"
          style={{ bottom: bottomInset + 12, backgroundColor: colors.backgroundCard, color: colors.error }}>
          {playlistLoadError}
        </p>
      )}
    </div>
  );
};

export default LibraryWallView;

import React, { useState, useEffect, useLayoutEffect, useRef, useCallback, useMemo, memo } from 'react';
import { Track, SlotId } from '../../types';
import { logger } from '../../services/logger';
import { getDesktopAPI } from '../../services/desktopAdapter';
import { useTranslation } from 'react-i18next';
import { themeManager } from '../../services/themes/themeManager';
import { toCoverThumb } from '../../services/covers/coverUrl';
import { ThemeConfig } from '../../types/theme';
import { resolveThemeAppearance } from '../../services/themes/themeAppearance';
import LibraryTrackRow from './LibraryTrackRow';
import DownloadStatusPill from '../wall/DownloadStatusPill';
import type { OnlineProgress } from '../../types/onlineProgress';
import { useLibraryBannerTransition } from './useLibraryBannerTransition';
import LibraryCollectionHeader, { type LibraryCollection } from './LibraryCollectionHeader';
import LibraryCollectionTitle from './LibraryCollectionTitle';
import LibraryCollectionSidebar from './LibraryCollectionSidebar';
import type { PlaylistSwitcherProps } from '../playlist-switcher/types';
import TrackMenu from '../TrackMenu';
import type { TrackDownloadQuality } from '../../domain/trackMenuItems';
import WallSelectionBar from '../wall/WallSelectionBar';
import MetadataEditorPopup from '../MetadataEditorPopup';
import ConfirmDialog from '../ConfirmDialog';
import { useLibraryTrackActions } from '../../hooks/useLibraryTrackActions';
import { useLibraryFileDrop } from '../../hooks/useLibraryFileDrop';
import { useLibraryVirtualScroll } from '../../hooks/useLibraryVirtualScroll';
import { commandPalette } from '../../hooks/useCommandPalette';
import LibraryOverlayScrollbar from './LibraryOverlayScrollbar';
import LibraryEmptyState, { getShortcutCaps, type EmptyStateAction } from './LibraryEmptyState';
import WallWelcome from '../wall/WallWelcome';
import { FLOATING_PLAYER_BOTTOM_INSET } from '../../constants/playerLayout';
import { getMacTitleBarLayout } from '../../shared/macTitleBarLayout';
import { WINDOWS_TITLE_BAR_HEIGHT } from '../../shared/windowsChrome';
import { useLibraryState } from '../../stores/libraryState';

/** The browsed slot's selection, scroll offset and filters come from the library store. */
interface LibraryViewProps {
  tracks: Track[];
  currentTrackId?: string;
  downloadProgress?: OnlineProgress;
  /** The current track is playing and visible, so its row's bars move. */
  nowPlayingAnimated?: boolean;
  /** Shown above the songs, like Apple Music's playlist header. */
  collection?: LibraryCollection | undefined;
  switcher?: PlaylistSwitcherProps | undefined;
  onTrackSelect: (index: number) => void;
  onRemoveTrack: (trackId: string) => void | Promise<void>;
  onRemoveMultipleTracks?: (trackIds: string[]) => void | Promise<void>;
  onImportClick?: () => void;
  onImportFolderClick?: (() => void) | undefined;
  importDisabled?: boolean;
  onOpenSettings?: () => void;
  onDropFiles?: (files: File[]) => void;
  onDropFilePaths?: (filePaths: { path: string; name: string }[]) => void;
  onReorderTracks?: (fromIndex: number, toIndex: number) => void;
  onUpdateTrack?: (track: Track) => void;
  /** Download an online-provider track to the local library. */
  onDownloadTrack?: (track: Track, quality: TrackDownloadQuality) => void;
  isFocusMode?: boolean;
  onScrollPositionChange?: (position: number) => void;
  autoLocateToken?: number;
  /** Pending palette "locate now playing" request, acknowledged once handled. */
  locateRequest?: number | null | undefined;
  onLocateRequestHandled?: ((token: number) => void) | undefined;
  importProgress?: { loaded: number; total: number } | null;
  onSwitchSlot: (slotId: SlotId, options?: { locateCurrentTrack?: boolean }) => Promise<void>;
  onCategoryChange: (selection: string | null) => void;
  /** Cloud sync is owned by the shell; the list shows its progress and can refresh it. */
  cloudLoadProgress?: { loaded: number; total: number } | null | undefined;
  onRefreshCloud?: (() => Promise<void>) | undefined;
  onLoadMorePlaylist?: () => void | Promise<void>;
  playlistLoading?: boolean;
  playlistHasMore?: boolean;
  playlistLoadError?: string | null;
  pendingLocateSlot?: SlotId | undefined;
  pendingLocateToken?: number | undefined;
  onPendingLocatePrepared?: (token: number) => void;
  onSlotContentReady?: (slot: SlotId) => void;
  onInitialPositionReady?: () => void;
  initialLayoutTrackId?: string | undefined;
}


/** Placeholder rows while a playlist's first page loads. */
const PLAYLIST_SKELETON_ROWS = 8;

const LibraryView: React.FC<LibraryViewProps> = memo(({
  tracks,
  downloadProgress,
  currentTrackId,
  nowPlayingAnimated = false,
  collection,
  switcher,
  onTrackSelect,
  onRemoveTrack,
  onRemoveMultipleTracks,
  onImportClick,
  onImportFolderClick,
  importDisabled = false,
  onOpenSettings,
  onDropFiles,
  onDropFilePaths,
  onReorderTracks,
  onUpdateTrack,
  onDownloadTrack,
  isFocusMode = false,
  onScrollPositionChange,
  autoLocateToken = 0,
  locateRequest,
  onLocateRequestHandled,
  importProgress,
  onSwitchSlot,
  onCategoryChange,
  cloudLoadProgress: loadProgress,
  onRefreshCloud: refreshCloudTracks,
  onLoadMorePlaylist,
  playlistLoading = false,
  playlistHasMore = false,
  playlistLoadError = null,
  pendingLocateSlot,
  pendingLocateToken,
  onPendingLocatePrepared,
  onSlotContentReady,
  onInitialPositionReady,
  initialLayoutTrackId,
}) => {
  const { t } = useTranslation();
  const dataSource = useLibraryState(state => state.viewSlot);
  const activeSlotId = useLibraryState(state => state.activeSlotId);
  const currentTrackIndex = useLibraryState(state => state.slots[state.viewSlot].currentTrackIndex);
  const savedScrollPosition = useLibraryState(state => state.slots[state.viewSlot].scrollPosition);
  const filterType = useLibraryState(state => state.slots[state.viewSlot].filterType);
  const bodyRef = useRef<HTMLDivElement>(null);
  const categorySelection = useLibraryState(state => state.slots[state.viewSlot].categorySelection);
  const desktopAPI = getDesktopAPI();
  const titleBarHeight = desktopAPI
    ? desktopAPI.platform === 'darwin' ? getMacTitleBarLayout(desktopAPI.osRelease).height
      : desktopAPI.platform === 'win32' ? WINDOWS_TITLE_BAR_HEIGHT : 36
    : 0;
  const progress = importProgress ?? (dataSource === 'cloud' ? loadProgress : null);
  const showCollection = filterType === 'default' && !!collection && (tracks.length > 0 || progress != null);
  useLibraryBannerTransition(bodyRef, showCollection && !isFocusMode);
  const [draggedIndex, setDraggedIndex] = useState<number | null>(null); // Track being reordered
  const [insertPosition, setInsertPosition] = useState<{ index: number; position: 'before' | 'after' } | null>(null); // Where to insert the dragged item
  const [scrollTop, setScrollTop] = useState(0);
  const [isRefreshing, setIsRefreshing] = useState(false);
  const handleRefreshCloud = useCallback(async () => {
    if (!refreshCloudTracks || isRefreshing) return;
    setIsRefreshing(true);
    try {
      await refreshCloudTracks();
    } finally {
      setIsRefreshing(false);
    }
  }, [refreshCloudTracks, isRefreshing]);

  const displayTracks = tracks;
  // 预计算 id→index 映射，避免在行渲染的 map 内每行调用 displayTracks.findIndex，
  // 把整体渲染从 O(n²) 降到 O(n)。tracks 变化时重建。
  const displayIndexMap = useMemo(() => {
    const map = new Map<string, number>();
    for (let i = 0; i < displayTracks.length; i++) {
      map.set(displayTracks[i]!.id, i);
    }
    return map;
  }, [displayTracks]);
  const [showLocateButton, setShowLocateButton] = useState(false);

  const selectedArtist = filterType === 'artist' ? categorySelection : null;
  const selectedAlbum = filterType === 'album' ? categorySelection : null;

  // Subscribe to theme changes
  const [currentTheme, setCurrentTheme] = useState<ThemeConfig>(themeManager.getCurrentTheme());
  useEffect(() => {
    const unsubscribe = themeManager.subscribe(() => {
      setCurrentTheme(themeManager.getCurrentTheme());
    });
    return unsubscribe;
  }, []);

  const filteredTracks = displayTracks;

  const uniqueArtists = useMemo(() => {
    const artistMap = new Map<string, { name: string; coverUrl?: string }>();
    displayTracks.forEach(track => {
      const artists = track.artist.split(/[/&、]/).map(a => a.trim()).filter(a => a);
      artists.forEach(artist => {
        if (!artistMap.has(artist)) {
          artistMap.set(artist, {
            name: artist,
            ...(track.coverUrl != null && { coverUrl: track.coverUrl })
          });
        }
      });
    });
    return Array.from(artistMap.values()).sort((a, b) => a.name.localeCompare(b.name));
  }, [displayTracks]);

  const uniqueAlbums = useMemo(() => {
    const albumMap = new Map<string, { name: string; artist: string; coverUrl?: string }>();
    displayTracks.forEach(track => {
      if (!albumMap.has(track.album)) {
        albumMap.set(track.album, {
          name: track.album,
          artist: track.artist,
          ...(track.coverUrl != null && { coverUrl: track.coverUrl })
        });
      }
    });
    return Array.from(albumMap.values()).sort((a, b) => a.name.localeCompare(b.name));
  }, [displayTracks]);

  // Filter tracks based on selected category
  const categoryFilteredTracks = useMemo(() => {
    if (filterType === 'default') return filteredTracks;
    if (filterType === 'artist' && selectedArtist) {
      return filteredTracks.filter(track => {
        const artists = track.artist.split(/[/&、]/).map(a => a.trim()).filter(a => a);
        return artists.includes(selectedArtist);
      });
    }
    if (filterType === 'album' && selectedAlbum) {
      return filteredTracks.filter(track => track.album === selectedAlbum);
    }
    return [];
  }, [filteredTracks, filterType, selectedArtist, selectedAlbum]);

  // Check if tracks actually changed (by comparing IDs)
  // Ref for the scrollable container
  const scrollContainerRef = useRef<HTMLDivElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const previousTrackIndexRef = useRef<number>(-1);
  const lastHandledAutoLocateTokenRef = useRef<number>(autoLocateToken);
  // A cross-slot locate prepares the target scroll position before its entrance.
  const skipNextScrollRestoreRef = useRef(false);
  // 实时记录 scrollTop，cleanup 时读此 ref 而非 DOM（避免 DOM 切换后 scrollTop 被 clamp）
  const lastScrollTopRef = useRef(0);

  const colors = currentTheme.colors;
  // 当前播放行都由行本身着色，随列表原生滚动：'floating'（默认主题）是 Apple Music
  // 式的强调色整行；'inline'（粗粝类主题）是主题主色实底。
  const playingIndicator = resolveThemeAppearance(currentTheme).playingIndicator;
  // inline 模式（粗粝类主题）下，浮动定位按钮也走粗粝风：实色底 + 黑色直角边框 + 硬阴影。
  const inlineFab = playingIndicator === 'inline';

  // Determine which tracks to use for calculations
  const activeTracks = filterType === 'default' ? filteredTracks : categoryFilteredTracks;

  const trackActions = useLibraryTrackActions({
    tracks: displayTracks,
    listedTracks: activeTracks,
    dataSource,
    filterType,
    categorySelection,
    onRemoveTrack,
    onRemoveMultipleTracks,
    onUpdateTrack,
    onDownloadTrack,
  });
  const {
    isSelecting, selectedIds, toggleSelectAll, toggleSelectOne, finishSelection,
    trackMenu, menuTrack, menuItemsFor, openTrackMenu, closeTrackMenu, handleTrackMenuAction,
  } = trackActions;

  const emptyContent = useMemo(() => {
    if (dataSource === 'cloud') {
      const actions: EmptyStateAction[] = [];
      if (refreshCloudTracks) {
        actions.push({
          label: t('library.refresh'),
          icon: 'refresh',
          variant: 'primary',
          busy: isRefreshing,
          onClick: () => { void handleRefreshCloud(); },
        });
      }
      if (onOpenSettings) {
        actions.push({
          label: t('browse.openSettings'),
          icon: 'settings',
          variant: 'secondary',
          onClick: onOpenSettings,
        });
      }
      return (
        <LibraryEmptyState
          icon="cloud_off"
          eyebrow={t('cloud.guideEyebrow')}
          title={t('library.noCloudTracks')}
          description={t('library.cloudEmptyHint')}
          actions={actions}
          testId="library-cloud-empty"
        />
      );
    }
    if (dataSource === 'online') {
      return (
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
            shortcutCaps: getShortcutCaps('toggleCommandPalette', t('welcome.space')),
          }]}
          testId="library-online-empty"
        />
      );
    }
    if (dataSource === 'playlist') {
      return (
        <LibraryEmptyState
          compact
          icon="queue_music"
          title={t('library.noPlaylistTracks')}
          testId="library-playlist-empty"
        />
      );
    }
    return (
      <WallWelcome
        onImport={onImportClick}
        onImportFolder={onImportFolderClick}
        importDisabled={importDisabled}
      />
    );
  }, [
    dataSource, handleRefreshCloud, importDisabled, isRefreshing,
    onImportClick, onImportFolderClick,
    onOpenSettings, refreshCloudTracks, t,
  ]);

  // The header no longer overlays the track list, so no top inset is needed.
  const topInset = 0;
  const playerInset = ['darwin', 'win32'].includes(desktopAPI?.platform ?? '')
    ? FLOATING_PLAYER_BOTTOM_INSET : 0;
  // Clear the floating selection bar (46px plus its gaps) when scrolling to the last row.
  const bottomInset = playerInset + (isSelecting ? 72 : 0);

  const {
    viewportHeight,
    baseRowHeight,
    rowStride,
    totalHeight,
    startIndex,
    endIndex,
    paddingTop,
    paddingBottom,
    rowMeasureRef,
  } = useLibraryVirtualScroll({
    itemCount: activeTracks.length,
    scrollTop,
    scrollContainerRef,
    listRef,
    isEditMode: isSelecting,
    topInset,
  });

  const shouldVirtualize = endIndex > startIndex || startIndex > 0;
  const visibleTracks = shouldVirtualize ? activeTracks.slice(startIndex, endIndex) : activeTracks;

  // Absolute content-y of a row. Keep the inset term shared with the virtual-scroll
  // math even though the in-flow library header currently makes it zero.
  const rowTop = (idx: number) => idx * rowStride + topInset;
  // Overscan rows and rows behind the player still need the floating progress fallback.
  const showsDownload = (id: string) => !isSelecting && visibleTracks.some((track, offset) => {
    const center = rowTop(startIndex + offset) + baseRowHeight / 2;
    return track.id === id && center >= scrollTop && center < scrollTop + viewportHeight - playerInset;
  });
  // Max scrollTop: list height (rows + top inset) plus bottom inset, minus viewport.
  const maxScrollTop = (clientHeight: number) =>
    Math.max(0, totalHeight + topInset + bottomInset - clientHeight);

  // Animation is disabled for better performance
  const shouldShowAnimation = false;

  // Track whether we've already auto-located to the playing track
  const hasAutoLocatedToTrackRef = useRef(false);
  const initialAnchor = useRef({ dataSource, id: initialLayoutTrackId });
  const anchorIndex = initialAnchor.current.dataSource === dataSource && initialAnchor.current.id && filterType === 'default'
    ? displayIndexMap.get(initialAnchor.current.id) : undefined;

  // Handle scroll position restoration and scroll to playing track on first load
  useEffect(() => {
    // 已经定位过，或没有有效曲目时跳过
    if (hasAutoLocatedToTrackRef.current || pendingLocateSlot === dataSource) return;
    if ((currentTrackIndex < 0 && anchorIndex == null) || tracks.length === 0) {
      onInitialPositionReady?.();
      return;
    }

    // 首次定位：等待 row height 计算完毕
    const timer = setTimeout(() => {
      if (!scrollContainerRef.current) {
        onInitialPositionReady?.();
        return;
      }

      const container = scrollContainerRef.current;
      const targetTop = anchorIndex != null
        ? rowTop(anchorIndex)
        : rowTop(currentTrackIndex) + baseRowHeight - container.clientHeight / 2;
      const maxTop = maxScrollTop(container.clientHeight);
      const clampedTop = Math.max(0, Math.min(targetTop, maxTop));

      container.scrollTop = clampedTop;
      lastScrollTopRef.current = clampedTop;
      setScrollTop(clampedTop);
      hasAutoLocatedToTrackRef.current = true;
      onInitialPositionReady?.();
      logger.debug(`[LibraryView] Initial track ${(anchorIndex ?? currentTrackIndex) + 1} at position ${clampedTop}`);
    }, 50);

    return () => clearTimeout(timer);
  }, [anchorIndex, currentTrackIndex, tracks.length, rowStride, baseRowHeight, totalHeight, topInset, bottomInset, pendingLocateSlot, dataSource, onInitialPositionReady]);

  // Restore scroll position when switching between local/cloud
  useEffect(() => {
    if (!scrollContainerRef.current) return;
    if (skipNextScrollRestoreRef.current) {
      skipNextScrollRestoreRef.current = false;
      return;
    }
    scrollContainerRef.current.scrollTop = savedScrollPosition;
    setScrollTop(savedScrollPosition);
  }, [dataSource]); // eslint-disable-line react-hooks/exhaustive-deps

  // Save scroll position on unmount
  useEffect(() => {
    return () => {
      // 用 ref 中记录的值而非 DOM scrollTop —— 此时 DOM 可能已切到新列表导致 scrollTop 被 clamp
      const finalScrollPosition = lastScrollTopRef.current;
      onScrollPositionChange?.(finalScrollPosition);
      logger.debug(`[LibraryView] Saved scroll position on unmount: ${finalScrollPosition} (${dataSource})`);
    };
  }, [onScrollPositionChange, dataSource]);

  // Get the index of current track in filtered list
  const currentTrackInFilteredIndex = useMemo(() => {
    if (!currentTrackId) return -1;
    const targetTracks = filterType === 'default' ? filteredTracks : categoryFilteredTracks;
    return targetTracks.findIndex(t => t.id === currentTrackId);
  }, [currentTrackId, filteredTracks, categoryFilteredTracks, filterType]);

  // When locating across slots, prepare the target list while its wrapper is
  // invisible. This deliberately happens before the GSAP entrance begins.
  useLayoutEffect(() => {
    if (pendingLocateSlot !== dataSource || pendingLocateToken == null) {
      onSlotContentReady?.(dataSource);
      return;
    }

    // The following normal effect must not restore the saved scroll position.
    skipNextScrollRestoreRef.current = true;
    let restoreTransitionFrame: number | undefined;
    let enterFrame: number | undefined;
    const frame = requestAnimationFrame(() => {
      const container = scrollContainerRef.current;
      if (container && currentTrackInFilteredIndex >= 0) {
        const itemTop = rowTop(currentTrackInFilteredIndex);
        const itemBottom = itemTop + baseRowHeight;
        const targetTop = itemBottom - container.clientHeight / 2;
        const clampedTop = Math.max(0, Math.min(targetTop, maxScrollTop(container.clientHeight)));
        container.scrollTop = clampedTop;
        lastScrollTopRef.current = clampedTop;
        setScrollTop(clampedTop);
        hasAutoLocatedToTrackRef.current = true;
      }
      // Keep the list wrapper hidden until React has committed the scrolled
      // rows, then start the wrapper entrance. Clearing pending state earlier
      // would rerun this effect and cancel these frames.
      restoreTransitionFrame = requestAnimationFrame(() => {
        enterFrame = requestAnimationFrame(() => {
          onPendingLocatePrepared?.(pendingLocateToken);
          onSlotContentReady?.(dataSource);
        });
      });
    });

    return () => {
      cancelAnimationFrame(frame);
      if (restoreTransitionFrame !== undefined) cancelAnimationFrame(restoreTransitionFrame);
      if (enterFrame !== undefined) cancelAnimationFrame(enterFrame);
    };
  }, [dataSource, pendingLocateSlot, pendingLocateToken, currentTrackInFilteredIndex, rowStride, baseRowHeight, totalHeight, bottomInset, onPendingLocatePrepared, onSlotContentReady]);

  // Auto-locate only when a track-switch action occurs.
  useEffect(() => {
    if (lastHandledAutoLocateTokenRef.current === autoLocateToken) {
      return;
    }
    lastHandledAutoLocateTokenRef.current = autoLocateToken;

    if (currentTrackInFilteredIndex < 0 || !scrollContainerRef.current) {
      return;
    }

    const container = scrollContainerRef.current;
    const timer = setTimeout(() => {
      // The optional ControlBar inset keeps located rows clear of the bottom overlay.
      const viewTop = container.scrollTop + topInset;
      const viewBottom = container.scrollTop + container.clientHeight - bottomInset;
      const itemTop = rowTop(currentTrackInFilteredIndex);
      const itemBottom = itemTop + baseRowHeight;

      if (itemTop >= viewTop && itemBottom <= viewBottom) {
        logger.debug(`[LibraryView] Track ${currentTrackInFilteredIndex + 1} is already visible, no auto-locate needed`);
        previousTrackIndexRef.current = currentTrackInFilteredIndex;
        setShowLocateButton(false);
        return;
      }

      const isNext = previousTrackIndexRef.current < 0 || currentTrackInFilteredIndex > previousTrackIndexRef.current;
      let targetTop: number;

      if (isFocusMode) {
        targetTop = itemTop < viewTop ? itemTop - topInset : itemBottom - (container.clientHeight - bottomInset);
      } else {
        targetTop = isNext ? itemBottom - (container.clientHeight - bottomInset) : itemTop - topInset;
      }

      const maxTop = maxScrollTop(container.clientHeight);
      const clampedTop = Math.max(0, Math.min(targetTop, maxTop));

      logger.debug(`[LibraryView] Auto-locating to track ${currentTrackInFilteredIndex + 1}`);
      container.scrollTo({ top: clampedTop, behavior: 'smooth' });
      previousTrackIndexRef.current = currentTrackInFilteredIndex;
      setShowLocateButton(false);
    }, 0);

    return () => clearTimeout(timer);
  }, [autoLocateToken, currentTrackInFilteredIndex, rowStride, baseRowHeight, totalHeight, isFocusMode, topInset, bottomInset]);

  // Check if current track is visible in viewport
  // Account for the overlaid ControlBar: a track underneath it must count as
  // "not visible" so the locate button stays on screen.
  const isCurrentTrackVisible = useCallback(() => {
    if (currentTrackInFilteredIndex < 0 || !scrollContainerRef.current) return false;
    const container = scrollContainerRef.current;
    const itemTop = rowTop(currentTrackInFilteredIndex);
    const itemBottom = itemTop + baseRowHeight;
    const viewportTop = scrollTop + topInset;
    const viewportBottom = scrollTop + container.clientHeight - bottomInset;
    return itemBottom >= viewportTop && itemTop <= viewportBottom;
  }, [currentTrackInFilteredIndex, rowStride, baseRowHeight, scrollTop, topInset, bottomInset]);

  const handleScroll = useCallback((e: React.UIEvent<HTMLDivElement>) => {
    const newScrollTop = e.currentTarget.scrollTop;
    lastScrollTopRef.current = newScrollTop;
    setScrollTop(newScrollTop);
    // Notify parent of scroll position change
    onScrollPositionChange?.(newScrollTop);

    if (dataSource === 'playlist' && filterType === 'default' && onLoadMorePlaylist && playlistHasMore && !playlistLoading) {
      const distanceToBottom = e.currentTarget.scrollHeight - newScrollTop - e.currentTarget.clientHeight;
      if (distanceToBottom < 240) void onLoadMorePlaylist();
    }

    // Check if current playing track is visible (only if it's in filtered results)
    const targetTracks = filterType === 'default' ? filteredTracks : categoryFilteredTracks;
    if (currentTrackInFilteredIndex >= 0 && targetTracks.length > 0) {
      const container = scrollContainerRef.current;
      if (container) {
        const itemTop = rowTop(currentTrackInFilteredIndex);
        const itemBottom = itemTop + baseRowHeight;
        // A track covered by the optional ControlBar is treated as out of view.
        const viewportTop = newScrollTop + topInset;
        const viewportBottom = newScrollTop + container.clientHeight - bottomInset;

        // Show locate button if current track is out of viewport
        const isVisible = itemBottom >= viewportTop && itemTop <= viewportBottom;
        setShowLocateButton(!isVisible);
      }
    } else if (dataSource !== activeSlotId && currentTrackId) {
      // Cross-slot: keep locate button visible regardless of scroll
      setShowLocateButton(true);
    } else {
      setShowLocateButton(false);
    }
  }, [onScrollPositionChange, onLoadMorePlaylist, playlistHasMore, playlistLoading, currentTrackInFilteredIndex, filteredTracks.length, categoryFilteredTracks.length, rowStride, baseRowHeight, filterType, dataSource, activeSlotId, currentTrackId, topInset, bottomInset]);

  const handleScrollToTop = useCallback(() => {
    const container = scrollContainerRef.current;
    if (!container) return;

    container.scrollTo({
      top: 0,
      behavior: 'smooth',
    });

    const targetTracks = filterType === 'default' ? filteredTracks : categoryFilteredTracks;
    if (currentTrackInFilteredIndex >= 0 && targetTracks.length > 0) {
      const itemTop = rowTop(currentTrackInFilteredIndex);
      const itemBottom = itemTop + baseRowHeight;
      const viewportTop = topInset;
      const viewportBottom = container.clientHeight - bottomInset;
      const isVisible = itemBottom >= viewportTop && itemTop <= viewportBottom;
      setShowLocateButton(!isVisible);
    } else if (dataSource !== activeSlotId && currentTrackId) {
      setShowLocateButton(true);
    } else {
      setShowLocateButton(false);
    }
  }, [onScrollPositionChange, currentTrackInFilteredIndex, filteredTracks.length, categoryFilteredTracks.length, rowStride, baseRowHeight, filterType, dataSource, activeSlotId, currentTrackId, topInset, bottomInset]);

  const { isDragging, handleDragOver, handleDragLeave, handleDrop } = useLibraryFileDrop({
    importDisabled,
    onDropFiles,
    onDropFilePaths,
  });

  const canManage = dataSource === 'local' || dataSource === 'online';
  const canReorder = canManage && filterType === 'default' && !!onReorderTracks && !isSelecting;

  const reorderSource = useRef<number | null>(null);
  const handleTrackDragStart = useCallback((e: React.DragEvent, index: number) => {
    if (!canReorder) { e.preventDefault(); return; }
    closeTrackMenu();
    e.dataTransfer.effectAllowed = 'move';
    e.dataTransfer.setData('text/plain', displayTracks[index]?.id ?? '');
    reorderSource.current = index;
    setDraggedIndex(index);
  }, [canReorder, closeTrackMenu, displayTracks]);
  const handleTrackDragOver = useCallback((e: React.DragEvent, index: number) => {
    if (reorderSource.current === null) return;
    e.preventDefault();
    e.stopPropagation();
    e.dataTransfer.dropEffect = 'move';
    const rect = e.currentTarget.getBoundingClientRect();
    setInsertPosition(reorderSource.current === index ? null : {
      index, position: e.clientY < rect.top + rect.height / 2 ? 'before' : 'after',
    });
  }, []);
  const handleTrackDragEnd = useCallback(() => {
    reorderSource.current = null;
    setDraggedIndex(null);
    setInsertPosition(null);
  }, []);
  const handleTrackDrop = useCallback((e: React.DragEvent, index: number) => {
    const from = reorderSource.current;
    if (from === null) return;
    e.preventDefault();
    e.stopPropagation();
    const rect = e.currentTarget.getBoundingClientRect();
    const target = index + (e.clientY >= rect.top + rect.height / 2 ? 1 : 0);
    handleTrackDragEnd();
    if (canReorder && from !== index) onReorderTracks?.(from, target);
  }, [canReorder, onReorderTracks, handleTrackDragEnd]);
  useEffect(() => { handleTrackDragEnd(); }, [dataSource, filterType, categorySelection, isSelecting, handleTrackDragEnd]);

  // Handle locate to current playing track
  const handleLocateToCurrentTrack = useCallback(async () => {
    if (dataSource !== activeSlotId) {
      // Cross-slot: switch view to the playing slot and trigger auto-locate
      await onSwitchSlot(activeSlotId, { locateCurrentTrack: true });
      return;
    }
    // Same slot: scroll to current track
    if (currentTrackInFilteredIndex < 0 || !scrollContainerRef.current) return;

    const container = scrollContainerRef.current;
    const itemTop = rowTop(currentTrackInFilteredIndex);
    const itemBottom = itemTop + baseRowHeight;
    const targetTop = itemBottom - container.clientHeight / 2; // Center the track
    const maxTop = maxScrollTop(container.clientHeight);
    const clampedTop = Math.max(0, Math.min(targetTop, maxTop));

    container.scrollTo({
      top: clampedTop,
      behavior: 'smooth'
    });
    setShowLocateButton(false);
    logger.debug(`[LibraryView] Located to current track ${currentTrackIndex + 1} (filtered index: ${currentTrackInFilteredIndex})`);
  }, [dataSource, activeSlotId, onSwitchSlot, currentTrackInFilteredIndex, currentTrackIndex, rowStride, baseRowHeight, totalHeight, topInset, bottomInset]);

  // The palette's "locate now playing" runs the same action as the locate button.
  useEffect(() => {
    if (locateRequest == null) return;
    void handleLocateToCurrentTrack();
    onLocateRequestHandled?.(locateRequest);
  }, [handleLocateToCurrentTrack, locateRequest, onLocateRequestHandled]);

  // Hide locate button when current track becomes visible (e.g., after clicking a new track to play)
  useEffect(() => {
    if (showLocateButton && isCurrentTrackVisible()) {
      setShowLocateButton(false);
    }
  }, [currentTrackId, showLocateButton, isCurrentTrackVisible]);

  // Anchor to the non-scrolling song pane, including in the artist/album browser.
  const locateButton = activeTracks.length > 0 &&
    ((showLocateButton && currentTrackInFilteredIndex >= 0) || (dataSource !== activeSlotId && currentTrackId)) && (
      <button
        type="button"
        onClick={handleLocateToCurrentTrack}
        className={`library-locate-fab${inlineFab ? ' library-locate-fab--inline' : ''} absolute w-9 h-9 shadow-md flex items-center justify-center transition-colors z-30 animate-fadeIn`}
        style={{ bottom: `clamp(0px, ${bottomInset + 24}px, 100% - 2.25rem)` }}
        aria-label={t('library.locateToCurrent')}
      >
        <span className="material-symbols-rounded text-lg">my_location</span>
      </button>
    );

  const trackPane = (
    <div className="library-track-pane relative isolate flex min-w-0 flex-1 flex-col" data-slot-content>
      {/* Reserve only the desktop window controls; the list has no outer padding. */}
      {titleBarHeight > 0 && <div aria-hidden="true" className="flex-shrink-0" style={{ height: titleBarHeight }} />}

      {/* Progress fallback when no collection header is shown. */}
      {progress && !(filterType === 'default' && collection) && (
        <div className="flex-shrink-0 px-4 py-2 text-sm" style={{ color: colors.textMuted }} role="status" aria-live="polite">
          <p>{t(importProgress ? 'library.importing' : 'library.loadingMetadata')}{progress.total > 0 ? ` ${Math.min(progress.loaded, progress.total)}/${progress.total}` : ''}</p>
          <div className="mt-1 overflow-hidden" style={{ backgroundColor: 'var(--theme-control-slider-track)', height: 'var(--theme-progress-height)', borderRadius: 'var(--theme-progress-radius)' }}>
            <div className="h-full transition-all duration-300" style={{
              width: `${progress.total > 0 ? Math.min(100, Math.max(0, progress.loaded / progress.total * 100)) : 0}%`,
              backgroundColor: 'var(--theme-control-slider-fill)',
              borderRadius: 'var(--theme-progress-radius)',
            }} />
          </div>
        </div>
      )}

      {/* 可滚动的歌曲列表 */}
      {filterType === 'default' ? (
        // The collection and the column labels stay put; only the songs scroll.
        <div className="library-body" ref={bodyRef}>
        {showCollection && collection ? (
          <LibraryCollectionHeader
            collection={collection}
            switcher={switcher}
            tracks={tracks}
            progress={progress ? {
              label: t(importProgress ? 'library.importing' : 'library.loadingMetadata'),
              loaded: progress.loaded,
              total: progress.total,
            } : null}
            onDoubleClick={handleScrollToTop}
          />
        ) : collection && switcher && (
          <div className="library-empty-switcher">
            <LibraryCollectionTitle title={collection.title} switcher={switcher} />
          </div>
        )}
        <div className="library-body__songs">
        {(filteredTracks.length > 0 || (dataSource === 'playlist' && playlistLoading)) && (
          <div className="library-track-header library-track-grid grid gap-4 px-4 py-2 mb-1 text-xs border-b select-none flex-shrink-0"
            onDoubleClick={handleScrollToTop}>
            <div className="library-track-fields">
              <span>{t('library.titleCol')}</span>
              <span className="library-track-artist">{t('metadataView.fieldArtist')}</span>
              <span className="library-track-album">{t('library.albumCol')}</span>
            </div>
            {!isSelecting && <span className="text-right">{t('library.timeCol')}</span>}
          </div>
        )}
        <div
          className="library-track-scroll-shell library-bleed flex-1 relative min-h-0 overflow-hidden"
        >
          {/* 拖放覆盖层 - 拖放时仅覆盖列表区域 */}
          {isDragging && (
            <div className="absolute inset-y-0 left-6 right-6 z-50 flex items-center justify-center bg-primary/10 backdrop-blur-sm r-surface border-2 border-dashed border-primary pointer-events-none animate-pulse">
              <div className="text-center">
                <span className="material-symbols-rounded text-6xl text-primary mb-4">upload_file</span>
                <p className="text-2xl font-bold text-primary mb-2">{t('library.dropFiles')}</p>
                <p className="text-sm" style={{ color: colors.textMuted }}>{t('library.supportFormats')}</p>
              </div>
            </div>
          )}

          <div
            ref={scrollContainerRef}
            className="library-track-scroll no-scrollbar h-full min-h-0 overflow-y-auto"
            onScroll={handleScroll}
          >
            {filteredTracks.length > 0 ? (
              <div
                ref={listRef}
                className="grid relative"
                style={{ paddingTop, paddingBottom: paddingBottom + bottomInset, gap: 'var(--theme-list-item-gap)', paddingRight: playingIndicator === 'inline' ? 6 : undefined }}
              >
                {insertPosition !== null && (
                  <div
                    className="absolute left-0 right-0 h-0.5 rounded-full shadow-lg z-20 transition-all duration-150"
                    style={{
                      top: paddingTop + (insertPosition.position === 'before'
                        ? (insertPosition.index - startIndex)
                        : (insertPosition.index - startIndex + 1)) * rowStride,
                      opacity: insertPosition.index >= startIndex - 1 && insertPosition.index < endIndex ? 1 : 0,
                      backgroundColor: colors.primary,
                      boxShadow: `0 0 10px ${colors.primary}`, borderRadius: 'var(--theme-progress-radius)',
                    }}
                  />
                )}
                {visibleTracks.map((track, idx) => {
                  const filteredIndex = startIndex + idx;
                  const isCurrentTrack = track.id === currentTrackId;
                  const isDragged = draggedIndex === filteredIndex;
                  return (
                    <LibraryTrackRow
                      key={track.id}
                      track={track}
                      download={downloadProgress?.[track.id]}
                      filteredIndex={filteredIndex}
                      isCurrentTrack={isCurrentTrack}
                      isSelecting={isSelecting}
                      isSelected={selectedIds.has(track.id)}
                      isDragged={isDragged}
                      shouldShowAnimation={shouldShowAnimation}
                      colors={colors}
                      playingIndicator={playingIndicator}
                      nowPlayingAnimated={nowPlayingAnimated && isCurrentTrack}
                      measureRef={idx === 0 ? rowMeasureRef : undefined}
                      realTrackIndex={displayIndexMap.get(track.id) ?? -1}
                      onTrackSelect={onTrackSelect}
                      onToggleSelect={toggleSelectOne}
                      hasMenu={menuItemsFor(track).length > 0}
                      canReorder={canReorder}
                      onOpenMenu={openTrackMenu}
                      onDrop={handleTrackDrop}
                      onDragStart={handleTrackDragStart}
                      onDragOver={handleTrackDragOver}
                      onDragEnd={handleTrackDragEnd}
                    />
                  );
                })}
              </div>
            ) : dataSource === 'playlist' && playlistLoading ? (
              <div className="grid" aria-busy="true" aria-label={t('common.loading')}
                style={{ gap: 'var(--theme-list-item-gap)', paddingBottom: bottomInset }}>
                {Array.from({ length: PLAYLIST_SKELETON_ROWS }, (_, index) => (
                  <div key={index} className="library-skeleton-row px-4" aria-hidden="true">
                    <span className="library-skeleton-row__cover" style={{ backgroundColor: colors.backgroundCard }} />
                    <span className="library-skeleton-row__lines">
                      <span style={{ backgroundColor: colors.backgroundCard, width: `${40 + (index * 17) % 35}%` }} />
                      <span style={{ backgroundColor: colors.backgroundCard, width: `${20 + (index * 11) % 20}%` }} />
                    </span>
                  </div>
                ))}
              </div>
            ) : progress != null ? (
              <div
                className="library-empty-stage"
                aria-busy="true"
                aria-label={t(importProgress ? 'library.importing' : 'library.loadingMetadata')}
                data-testid="library-loading-stage"
                style={{ '--empty-bottom-inset': `${bottomInset}px` } as React.CSSProperties}
              />
            ) : (
              <div
                className="library-empty-stage"
                style={{ '--empty-bottom-inset': `${bottomInset}px` } as React.CSSProperties}
              >
                {emptyContent}
              </div>
            )}
          </div>
          {locateButton}
          <LibraryOverlayScrollbar
            scrollRef={scrollContainerRef}
            contentHeight={totalHeight + bottomInset}
            bottomInset={bottomInset}
          />
        </div>
        </div>
        </div>
      ) : (
        <div className="library-bleed flex-1 flex gap-4 overflow-hidden">
          {/* 左侧分类列表 */}
          <div
            className="library-category-list w-64 flex-shrink-0 overflow-y-auto no-scrollbar"
            style={bottomInset ? { paddingBottom: bottomInset } : undefined}
          >
            <div className="text-xs font-bold uppercase tracking-widest mb-2 px-2" style={{ color: colors.textMuted }}>
              {t(filterType === 'artist' ? 'library.artistList' : 'library.albumList')}
            </div>
            <div className="flex flex-col gap-1">
              {filterType === 'artist' ? (
                uniqueArtists.map((artist) => (
                  <button
                    key={artist.name}
                    onClick={() => onCategoryChange(artist.name)}
                    className="library-category-row flex items-center gap-3 px-3 py-2 r-control"
                    data-selected={selectedArtist === artist.name || undefined}
                  >
                    {artist.coverUrl && (
                      <img
                        src={toCoverThumb(artist.coverUrl, 128)}
                        alt=""
                        className="w-10 h-10 r-media-sm object-cover"
                        loading="lazy"
                        decoding="async"
                        width={40}
                        height={40}
                      />
                    )}
                    <span className="text-sm truncate">{artist.name}</span>
                  </button>
                ))
              ) : (
                uniqueAlbums.map((album) => (
                  <button
                    key={album.name}
                    onClick={() => onCategoryChange(album.name)}
                    className="library-category-row flex items-center gap-3 px-3 py-2 r-control"
                    data-selected={selectedAlbum === album.name || undefined}
                  >
                    {album.coverUrl && (
                      <img
                        src={toCoverThumb(album.coverUrl, 128)}
                        alt=""
                        className="w-10 h-10 r-media-sm object-cover"
                        loading="lazy"
                        decoding="async"
                        width={40}
                        height={40}
                      />
                    )}
                    <div className="min-w-0 flex-1">
                      <p className="text-sm truncate">{album.name}</p>
                      <p className="text-xs truncate" style={{ color: colors.textMuted }}>{album.artist}</p>
                    </div>
                  </button>
                ))
              )}
            </div>
          </div>

           {/* 右侧歌曲列表 */}
           <div className="library-track-pane flex-1 flex flex-col min-w-0 relative overflow-hidden">
             {/* 拖放覆盖层 - 拖放时仅覆盖列表区域 */}
             {isDragging && (
               <div className="absolute inset-y-0 left-6 right-6 z-50 flex items-center justify-center bg-primary/10 backdrop-blur-sm r-surface border-2 border-dashed border-primary pointer-events-none animate-pulse">
                 <div className="text-center">
                   <span className="material-symbols-rounded text-6xl text-primary mb-4">upload_file</span>
                   <p className="text-2xl font-bold text-primary mb-2">{t('library.dropFiles')}</p>
                   <p className="text-sm" style={{ color: colors.textMuted }}>{t('library.supportFormats')}</p>
                 </div>
               </div>
             )}
             {visibleTracks.length > 0 && (
               <div className="library-bleed flex-shrink-0">
                 <div
                   className="library-track-header library-track-grid grid gap-4 px-4 py-2 mb-1 text-xs border-b select-none"
                   onDoubleClick={handleScrollToTop}
                 >
                   <span>{t('library.titleCol')}</span>
                   {!isSelecting && <span className="text-right">{t('library.timeCol')}</span>}
                 </div>
               </div>
             )}
             <div className="library-track-scroll-shell library-bleed flex-1 relative min-h-0 overflow-hidden">

              <div
                ref={scrollContainerRef}
                className="library-track-scroll no-scrollbar h-full min-h-0 overflow-y-auto"
                onScroll={handleScroll}
              >
                 {visibleTracks.length > 0 ? (
                   <div
                     ref={listRef}
                     className="grid relative"
                     style={{ paddingTop, paddingBottom: paddingBottom + bottomInset, gap: 'var(--theme-list-item-gap)', paddingRight: playingIndicator === 'inline' ? 6 : undefined }}
                   >
                      {visibleTracks.map((track, idx) => (
                        <LibraryTrackRow key={track.id} track={track} filteredIndex={startIndex + idx}
                          download={downloadProgress?.[track.id]}
                          realTrackIndex={displayIndexMap.get(track.id) ?? -1}
                          isCurrentTrack={track.id === currentTrackId} isSelecting={isSelecting}
                          isSelected={selectedIds.has(track.id)} isDragged={false} hasMenu={menuItemsFor(track).length > 0} canReorder={false}
                          shouldShowAnimation={shouldShowAnimation} colors={colors} playingIndicator={playingIndicator}
                          nowPlayingAnimated={nowPlayingAnimated && track.id === currentTrackId}
                          measureRef={idx === 0 ? rowMeasureRef : undefined} onTrackSelect={onTrackSelect}
                          onToggleSelect={toggleSelectOne} onOpenMenu={openTrackMenu}
                          onDragStart={handleTrackDragStart} onDragOver={handleTrackDragOver}
                          onDrop={handleTrackDrop} onDragEnd={handleTrackDragEnd} />
                      ))}
                  </div>
                ) : (
                  <div
                    className="library-empty-stage"
                    style={{ '--empty-bottom-inset': `${bottomInset}px` } as React.CSSProperties}
                  >
                    <LibraryEmptyState
                      compact
                      icon="music_note"
                      title={t(filterType === 'artist' ? 'library.selectArtist' : 'library.selectAlbum')}
                    />
                  </div>
                )}
              </div>
              {locateButton}
              <LibraryOverlayScrollbar
                scrollRef={scrollContainerRef}
                contentHeight={totalHeight + bottomInset}
                bottomInset={bottomInset}
              />
            </div>
          </div>
        </div>
      )}
    </div>
  );

  return (
    <div
      className="library-view w-full flex h-full relative transition-colors duration-300"
      data-row-style={playingIndicator}
      onDragOver={handleDragOver}
      onDragLeave={handleDragLeave}
      onDrop={handleDrop}
    >
      {switcher && switcher.items.length > 0 && (
        <LibraryCollectionSidebar {...switcher} titleBarHeight={titleBarHeight} bottomInset={playerInset} />
      )}
      {trackPane}
      {downloadProgress && <DownloadStatusPill progress={downloadProgress} showsDownload={showsDownload} />}

      {isSelecting && (
        <WallSelectionBar
          count={selectedIds.size}
          total={activeTracks.length}
          bottom={playerInset + 16}
          onToggleAll={toggleSelectAll}
          onRemove={trackActions.requestBatchDelete}
          onDone={finishSelection}
        />
      )}

      {trackMenu && menuTrack && !isSelecting && <TrackMenu position={trackMenu} colors={colors}
        items={menuItemsFor(menuTrack)} onClose={closeTrackMenu}
        onAction={id => handleTrackMenuAction(menuTrack, id)} />}

      <ConfirmDialog
        isOpen={trackActions.deleteConfirm !== null}
        title={t('library.removeConfirmTitle')}
        message={trackActions.deleteConfirm === 'batch'
          ? t('library.removeSelectedConfirmMessage', { count: selectedIds.size })
          : t('library.removeConfirmMessage')}
        confirmLabel={t('library.remove')}
        getIcon={trackActions.getRemovalIcon}
        busy={trackActions.isRemoving}
        error={trackActions.removalError ? t('library.removalFailed') : null}
        onConfirm={trackActions.confirmDelete}
        onCancel={trackActions.cancelDelete}
      />

      {/* Metadata editor popup */}
      {trackActions.editingTrack && (
        <MetadataEditorPopup
          track={trackActions.editingTrack}
          isOpen={trackActions.isMetadataEditorOpen}
          onUpdateTrack={(updatedTrack) => {
            onUpdateTrack?.(updatedTrack);
          }}
          onClose={trackActions.closeMetadataEditor}
          onExited={trackActions.clearEditingTrack}
        />
      )}

      {dataSource === 'playlist' && playlistLoadError && (
        <div
          className="absolute left-1/2 z-30 flex max-w-[calc(100%-32px)] -translate-x-1/2 items-center gap-1.5 r-control px-3 py-2 text-xs shadow-lg"
          style={{
            bottom: bottomInset + 12,
            backgroundColor: colors.backgroundCard,
            border: `1px solid ${colors.borderLight}`,
            color: colors.error,
          }}
        >
          {playlistLoadError}
        </div>
      )}
    </div>
  );
});

LibraryView.displayName = 'LibraryView';

export default LibraryView;

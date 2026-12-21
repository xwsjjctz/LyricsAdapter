import React, { memo } from 'react';
import { Track } from '../../types';
import { useTranslation } from 'react-i18next';
import { ThemeColors } from '../../types/theme';
import TrackCover from '../TrackCover';
import TrackDownloadProgress from '../TrackDownloadProgress';
import type { OnlineProgressEntry } from '../../types/onlineProgress';
import TrackSelectionMark from '../TrackSelectionMark';
import NowPlayingBars from '../NowPlayingBars';
import { formatDuration } from '../../shared/formatDuration';
import { isPlainEnter } from '../../shared/keyboard';

interface LibraryTrackRowProps {
  track: Track;
  filteredIndex: number;
  realTrackIndex: number;
  isCurrentTrack: boolean;
  isSelecting: boolean;
  isSelected: boolean;
  isDragged: boolean;
  /** A context menu has at least one action for this row. */
  hasMenu: boolean;
  canReorder: boolean;
  shouldShowAnimation: boolean;
  colors: ThemeColors;
  playingIndicator?: 'floating' | 'inline';
  /** The current track is playing (and visible), so its bars move. */
  nowPlayingAnimated?: boolean;
  measureRef?: ((node: HTMLDivElement | null) => void) | undefined;
  onTrackSelect: (index: number) => void;
  onToggleSelect: (id: string) => void;
  onOpenMenu: (track: Track, x: number, y: number, trigger: HTMLElement) => void;
  onDragStart?: ((e: React.DragEvent, index: number) => void) | undefined;
  onDragOver?: ((e: React.DragEvent, index: number) => void) | undefined;
  onDrop?: ((e: React.DragEvent, index: number) => void) | undefined;
  onDragEnd?: (() => void) | undefined;
  download?: OnlineProgressEntry | undefined;
}

/** Shared by the default list and artist/album lists. Selection never plays audio. */
const LibraryTrackRow: React.FC<LibraryTrackRowProps> = memo(({
  track, filteredIndex, realTrackIndex, isCurrentTrack, isSelecting, isSelected,
  isDragged, hasMenu, canReorder, shouldShowAnimation, colors,
  playingIndicator = 'floating', nowPlayingAnimated = false, measureRef, onTrackSelect, onToggleSelect,
  onOpenMenu, onDragStart, onDragOver, onDrop, onDragEnd, download,
}) => {
  const { t } = useTranslation();
  const isUnavailable = track.available === false;
  const canDrag = canReorder && !isSelecting;
  const activate = () => {
    if (isSelecting) onToggleSelect(track.id);
    else if (!isUnavailable && realTrackIndex >= 0) onTrackSelect(realTrackIndex);
  };
  const inlineCurrent = !isSelecting && isCurrentTrack && playingIndicator === 'inline';
  return (
    <div
      ref={measureRef}
      data-track-index={realTrackIndex}
      data-track-id={track.id}
      tabIndex={0}
      draggable={canDrag}
      onDragStart={e => { if (canDrag && onDragStart) onDragStart(e, filteredIndex); else e.preventDefault(); }}
      onDragOver={e => onDragOver?.(e, filteredIndex)}
      onDrop={e => onDrop?.(e, filteredIndex)}
      onDragEnd={onDragEnd}
      onClick={activate}
      onContextMenu={e => {
        if (!hasMenu || isSelecting) return;
        e.preventDefault();
        onOpenMenu(track, e.clientX, e.clientY, e.currentTarget);
      }}
      onKeyDown={e => {
        if (e.target !== e.currentTarget) return;
        // Space stays the global play/pause shortcut; see isPlainEnter for modifiers.
        if (isPlainEnter(e)) { e.preventDefault(); activate(); }
        if (hasMenu && !isSelecting && (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10'))) {
          e.preventDefault();
          const rect = e.currentTarget.getBoundingClientRect();
          onOpenMenu(track, rect.right - 220, rect.bottom, e.currentTarget);
        }
      }}
      style={{
        animation: shouldShowAnimation ? `fadeInUp 0.3s ease-out ${Math.min(filteredIndex, 15) * 0.03}s both` : undefined,
        // The floating band marks the current track in the default themes; inline themes fill the row.
        backgroundColor: inlineCurrent ? colors.primary : undefined,
        border: 'var(--theme-control-border-width) solid var(--theme-list-item-border)',
        borderBottom: 'none', borderRadius: 'var(--library-row-radius)',
        paddingTop: 'var(--theme-list-item-padding-y)', paddingBottom: 'var(--theme-list-item-padding-y)',
        boxShadow: inlineCurrent ? 'var(--theme-elevated-shadow)' : undefined,
        zIndex: inlineCurrent ? 20 : undefined,
      }}
      data-current={isCurrentTrack && !isSelecting ? 'true' : undefined}
      data-selecting={isSelecting || undefined}
      data-selected={isSelecting && isSelected ? 'true' : undefined}
      className={`library-track-grid library-track-row grid gap-4 px-4 transition-colors items-center relative z-10 ${isDragged ? 'opacity-40 cursor-grabbing' : 'cursor-default'}`}
    >
      <div className="flex items-center gap-3 min-w-0">
        <span className="library-track-row__art">
          <TrackCover trackId={track.id} filePath={track.filePath} fallbackUrl={track.coverUrl}
            className="library-track-row__cover size-10 shrink-0 object-cover" style={{ borderRadius: 'var(--library-cover-radius)' }} />
          {isCurrentTrack && !isSelecting && <NowPlayingBars animated={nowPlayingAnimated} />}
        </span>
        <div className="library-track-fields min-w-0 flex-1">
          <p className="library-track-row__title text-sm truncate" style={inlineCurrent ? { color: 'var(--theme-control-current-track-fg)' } : undefined}>
            {track.title}
            {isUnavailable && <span className="text-xs ml-2" style={{ color: '#facc15' }}>{t('library.needReimport')}</span>}
          </p>
          <div className="library-track-row__subtitle text-xs truncate" style={inlineCurrent ? { color: 'var(--theme-control-current-track-fg)' } : undefined}>
            <span className="library-track-artist">{track.artist}</span>
            {track.artist && track.album && <span className="library-track-separator"> — </span>}
            <span className="library-track-album">{track.album}</span>
          </div>
        </div>
      </div>
      {isSelecting ? (
        <label className="library-track-row__check" onClick={e => e.stopPropagation()}>
          <input className="sr-only" type="checkbox" checked={isSelected}
            aria-label={t('library.selectTrack', { title: track.title })}
            onChange={() => onToggleSelect(track.id)} />
          <TrackSelectionMark selected={isSelected} />
        </label>
      ) : (
        <div className="library-track-row__time text-sm text-right tabular-nums"
          style={inlineCurrent ? { color: 'var(--theme-control-current-track-fg)' } : undefined}>
          {download?.type === 'download' && !download.status
            ? <TrackDownloadProgress entry={download} title={track.title} />
            : formatDuration(track.duration)}
        </div>
      )}
    </div>
  );
});
export default LibraryTrackRow;

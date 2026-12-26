import { forwardRef, type CSSProperties } from 'react';
import { useTranslation } from 'react-i18next';
import type { TFunction } from 'i18next';
import type { Track } from '../../types';
import TrackCover from '../TrackCover';
import { DEFAULT_COVER_ARTWORK_URL, realCoverUrl } from '../../services/covers/coverUrl';
import { useCoverPalette } from '../../hooks/useCoverPalette';
import type { PlaylistSwitcherProps } from '../playlist-switcher/types';
import LibraryCollectionTitle from './LibraryCollectionTitle';

/** What the list shows: a source (local, cloud, history) or an online playlist. */
export interface LibraryCollection {
  title: string;
  /** The playlist's own artwork; sources without one show their first covers. */
  coverUrl: string | null;
  /** Songs in the collection, which a playlist may not have loaded yet. */
  trackCount: number;
}

/** Active import or cloud metadata loading progress shown inside the collection header. */
export interface LibraryCollectionProgress {
  label: string;
  loaded: number;
  total: number;
}

interface LibraryCollectionHeaderProps {
  collection: LibraryCollection;
  switcher?: PlaylistSwitcherProps | undefined;
  tracks: readonly Track[];
  progress?: LibraryCollectionProgress | null | undefined;
  onDoubleClick?: () => void;
}

const MOSAIC_SIZE = 4;

/** The collection's length in minutes, or hours and minutes past an hour. */
function totalDuration(tracks: readonly Track[], t: TFunction): string {
  // Under a minute still reads as one, never "0 minutes".
  const minutes = Math.max(1, Math.round(tracks.reduce((sum, track) => sum + (track.duration || 0), 0) / 60));
  if (minutes < 60) return t('library.totalMinutes', { count: minutes });
  return t('library.totalHours', { hours: Math.floor(minutes / 60), minutes: minutes % 60 });
}

/**
 * Apple Music's playlist header above the song list: the artwork (or a mosaic
 * of the first covers), the name, a short count, and any active loading progress.
 */
const LibraryCollectionHeader = forwardRef<HTMLDivElement, LibraryCollectionHeaderProps>(({
  collection,
  switcher,
  tracks,
  progress = null,
  onDoubleClick,
}, ref) => {
  const { t } = useTranslation();
  const cover = realCoverUrl(collection.coverUrl);
  const mosaic = !cover && tracks.length >= MOSAIC_SIZE ? tracks.slice(0, MOSAIC_SIZE) : null;
  const first = tracks[0];
  const palette = useCoverPalette(cover || first?.coverUrl);
  const isLoading = progress !== null;
  // Never display an incomplete duration while metadata or tracks are still streaming in.
  const complete = !isLoading && tracks.length >= collection.trackCount;
  const showCount = collection.trackCount > 0 || !isLoading;
  const details = showCount
    ? [
      t('library.playlistSongCount', { count: collection.trackCount }),
      ...(complete && tracks.length > 0 ? [totalDuration(tracks, t)] : []),
    ].join(' · ')
    : '';
  const hasKnownTotal = progress !== null && progress.total > 0;
  const clampedLoaded = hasKnownTotal ? Math.min(progress.loaded, progress.total) : 0;
  const percent = hasKnownTotal ? Math.min(100, Math.max(0, (clampedLoaded / progress.total) * 100)) : 0;

  return (
    <div ref={ref} className="library-collection-header" onDoubleClick={onDoubleClick}
      style={palette ? { '--collection-color': palette[0], '--collection-secondary': palette[1] } as CSSProperties : undefined}>
      <div className="library-collection-header__art" aria-hidden="true">
        {cover ? (
          <img src={cover} alt="" draggable={false}
            onError={event => {
              if (event.currentTarget.src !== DEFAULT_COVER_ARTWORK_URL) event.currentTarget.src = DEFAULT_COVER_ARTWORK_URL;
            }} />
        ) : mosaic ? (
          <div className="library-collection-header__mosaic">
            {mosaic.map(track => (
              <span key={track.id} className="library-collection-header__sleeve">
                <TrackCover trackId={track.id} filePath={track.filePath} fallbackUrl={track.coverUrl} className="h-full w-full object-cover" />
              </span>
            ))}
          </div>
        ) : first ? (
          <TrackCover trackId={first.id} filePath={first.filePath} fallbackUrl={first.coverUrl} className="h-full w-full object-cover" />
        ) : (
          <img src={DEFAULT_COVER_ARTWORK_URL} alt="" draggable={false} />
        )}
      </div>
      <div className="library-collection-header__text">
        <LibraryCollectionTitle title={collection.title} switcher={switcher} />
        {details && <p className="library-collection-header__details">{details}</p>}
        {progress && (
          <div className="library-collection-header__progress" role="status" aria-live="polite">
            <div className="library-collection-header__progress-meta">
              <span className="library-collection-header__progress-label">{progress.label}</span>
              {hasKnownTotal && (
                <span className="library-collection-header__progress-count">
                  {clampedLoaded}/{progress.total}
                </span>
              )}
            </div>
            <div
              className="library-collection-header__progress-track"
              role="progressbar"
              aria-label={progress.label}
              aria-valuemin={0}
              aria-valuemax={hasKnownTotal ? progress.total : undefined}
              aria-valuenow={hasKnownTotal ? clampedLoaded : undefined}
            >
              <div
                className={`library-collection-header__progress-fill${hasKnownTotal ? '' : ' library-collection-header__progress-fill--indeterminate'}`}
                style={hasKnownTotal ? { width: `${percent}%` } : undefined}
              />
            </div>
          </div>
        )}
      </div>
    </div>
  );
});
LibraryCollectionHeader.displayName = 'LibraryCollectionHeader';

export default LibraryCollectionHeader;

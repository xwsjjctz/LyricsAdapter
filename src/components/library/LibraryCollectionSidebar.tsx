import { memo, useLayoutEffect, useRef } from 'react';
import { useTranslation } from 'react-i18next';
import TrackCover from '../TrackCover';
import type { PlaylistSwitcherProps } from '../playlist-switcher/types';

interface Props extends PlaylistSwitcherProps {
  titleBarHeight: number;
  bottomInset: number;
}

const LibraryCollectionSidebar = memo(function LibraryCollectionSidebar({
  items, activeId, titleBarHeight, bottomInset,
}: Props) {
  const { t } = useTranslation();
  const scroll = useRef<HTMLDivElement>(null);
  const activeIndex = items.findIndex(item => item.id === activeId);

  // Keyboard navigation can select a playlist while the sidebar is hidden.
  // Reveal it on return to landscape without scrolling the song list.
  useLayoutEffect(() => {
    const list = scroll.current;
    if (!list || activeIndex === -1) return;
    const reveal = () => {
      const current = list.querySelector<HTMLButtonElement>('[aria-current="true"]');
      if (!current || !list.clientHeight) return;
      const top = current.offsetTop;
      const bottom = top + current.offsetHeight;
      if (top < list.scrollTop) list.scrollTop = top;
      else if (bottom > list.scrollTop + list.clientHeight) list.scrollTop = bottom - list.clientHeight;
    };
    reveal();
    const observer = new ResizeObserver(reveal);
    observer.observe(list);
    return () => observer.disconnect();
  }, [activeId, activeIndex]);

  const group = (label: string, entries: Props['items']) => entries.length > 0 && (
    <section>
      <h3>{label}</h3>
      {entries.map(item => (
        <button key={item.id} type="button" aria-current={item.id === activeId || undefined}
          onClick={() => { if (item.id !== activeId) item.run(); }}>
          <TrackCover trackId={item.id} fallbackUrl={item.coverUrl} thumbSize={80} className="object-cover" />
          <span className="min-w-0">
            <span className="block truncate">{item.name}</span>
            <small className="block truncate">{item.detail}</small>
          </span>
        </button>
      ))}
    </section>
  );
  return (
    <aside className="library-collection-sidebar" aria-label={t('playlistSwitcher.label')}
      style={{ paddingTop: titleBarHeight, paddingBottom: bottomInset }}>
      <div ref={scroll} className="library-collection-sidebar__scroll" onKeyDown={event => {
        if (event.key === ' ' || event.key === 'Enter') event.stopPropagation();
      }}>
        {group(t('sidebar.library'), items.filter(item => !item.id.startsWith('playlist:')))}
        {group(t('sidebar.playlists'), items.filter(item => item.id.startsWith('playlist:')))}
      </div>
    </aside>
  );
});

export default LibraryCollectionSidebar;

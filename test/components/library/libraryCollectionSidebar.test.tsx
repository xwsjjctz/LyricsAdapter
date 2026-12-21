import { fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import LibraryCollectionSidebar from '@/components/library/LibraryCollectionSidebar';
import i18n from '@/services/i18n';

describe('landscape library navigation', () => {
  let resize: () => void;
  beforeEach(() => {
    vi.stubGlobal('ResizeObserver', class {
      constructor(callback: () => void) { resize = callback; }
      observe() {}
      disconnect() {}
    });
  });
  afterEach(() => { vi.unstubAllGlobals(); });

  const items = [
    { id: 'source:local', name: 'Local', detail: '6 tracks', icon: 'hard_drive', run: vi.fn() },
    { id: 'cloud:webdav', name: 'WebDAV', detail: '2 tracks', icon: 'cloud', run: vi.fn() },
    { id: 'playlist:one:1', name: 'Road trip', detail: '4 tracks', icon: 'queue_music', coverUrl: 'cover://road', run: vi.fn() },
  ] as const;

  it('groups sources and playlists and only invokes a different browsing target', () => {
    const { rerender } = render(<LibraryCollectionSidebar items={items} activeId="cloud:webdav"
      titleBarHeight={32} bottomInset={102} />);
    expect(screen.getByText(i18n.t('sidebar.library')).closest('section')).toHaveTextContent('WebDAV');
    expect(screen.getByText(i18n.t('sidebar.playlists')).closest('section')).toHaveTextContent('Road trip');
    const current = screen.getByRole('button', { name: /WebDAV/ });
    expect(current).toHaveAttribute('aria-current', 'true');
    fireEvent.click(current);
    expect(items[1].run).not.toHaveBeenCalled();
    const playlist = screen.getByRole('button', { name: /Road trip/ });
    expect(playlist.querySelector('img')).toHaveAttribute('src', 'cover://road?size=80');
    fireEvent.click(playlist);
    expect(items[2].run).toHaveBeenCalledOnce();
    rerender(<LibraryCollectionSidebar items={items.slice(0, 2)} activeId="source:local"
      titleBarHeight={32} bottomInset={102} />);
    expect(screen.queryByText(i18n.t('sidebar.playlists'))).toBeNull();
    expect(current).not.toHaveAttribute('aria-current');
  });

  it('reveals the active playlist when the sidebar becomes visible', () => {
    render(<LibraryCollectionSidebar items={items} activeId="playlist:one:1" titleBarHeight={0} bottomInset={0} />);
    const current = screen.getByRole('button', { name: /Road trip/ });
    const list = current.closest('.library-collection-sidebar__scroll')!;
    Object.defineProperty(list, 'clientHeight', { value: 120 });
    Object.defineProperties(current, { offsetTop: { value: 180 }, offsetHeight: { value: 50 } });
    resize();
    expect(list.scrollTop).toBe(110);
  });
});

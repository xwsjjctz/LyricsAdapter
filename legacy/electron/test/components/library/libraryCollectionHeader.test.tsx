import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import LibraryCollectionHeader from '@/components/library/LibraryCollectionHeader';
import i18n from '@/services/i18n';
import type { Track } from '@/types';

vi.mock('@/components/TrackCover', () => ({ default: ({ trackId }: { trackId: string }) => <div data-testid={`cover-${trackId}`} /> }));

const tracks = (count: number, duration = 200): Track[] => Array.from({ length: count }, (_, index) => ({
  id: `t${index}`, title: `Song ${index}`, artist: 'Artist', album: 'Album', duration, audioUrl: '',
}));

describe('library collection header', () => {
  it('marks the browsing source and only runs a different choice on confirmation', () => {
    const local = vi.fn();
    const playlist = vi.fn();
    const onDoubleClick = vi.fn();
    const switcher = { activeId: 'source:local', items: [
      { id: 'source:local', name: 'Local', detail: '6', icon: 'hard_drive', run: local },
      { id: 'playlist:one:123', name: 'Road trip', detail: '4', icon: 'queue_music', run: playlist },
    ] };
    render(<LibraryCollectionHeader collection={{ title: 'Local', coverUrl: null, trackCount: 6 }}
      switcher={switcher} tracks={tracks(6)} onDoubleClick={onDoubleClick} />);
    const trigger = screen.getByRole('button', { name: /Local/ });
    fireEvent.doubleClick(trigger);
    expect(onDoubleClick).not.toHaveBeenCalled();
    fireEvent.click(trigger);
    const current = screen.getByRole('menuitemradio', { checked: true });
    expect(current).toHaveFocus();
    fireEvent.keyDown(current, { key: 'ArrowDown' });
    const next = screen.getByRole('menuitemradio', { name: /Road trip/ });
    expect(next).toHaveFocus();
    fireEvent.keyDown(next, { key: 'Escape' });
    expect(trigger).toHaveFocus();
    expect(playlist).not.toHaveBeenCalled();
    fireEvent.click(trigger);
    fireEvent.click(screen.getByRole('menuitemradio', { checked: true }));
    expect(local).not.toHaveBeenCalled();
    fireEvent.click(trigger);
    fireEvent.click(screen.getByRole('menuitemradio', { name: /Road trip/ }));
    expect(playlist).toHaveBeenCalledOnce();
    expect(screen.queryByRole('menu')).toBeNull();
  });

  it('shows a source as a mosaic of its first four covers with its count and length', () => {
    render(<LibraryCollectionHeader collection={{ title: 'Local', coverUrl: null, trackCount: 6 }} tracks={tracks(6, 600)} />);
    expect(screen.getByRole('heading', { name: 'Local' })).toBeInTheDocument();
    expect(screen.getAllByTestId(/^cover-/).map(node => node.dataset['testid'])).toEqual(['cover-t0', 'cover-t1', 'cover-t2', 'cover-t3']);
    expect(screen.getByText(`${i18n.t('library.playlistSongCount', { count: 6 })} · ${i18n.t('library.totalHours', { hours: 1, minutes: 0 })}`)).toBeInTheDocument();
  });

  it('uses a playlist\'s own artwork, and leaves out the length until every song has loaded', () => {
    const { container } = render(<LibraryCollectionHeader collection={{ title: 'Road Trip', coverUrl: 'https://cdn.example/cover.jpg', trackCount: 40 }} tracks={tracks(20)} />);
    expect(container.querySelector('img')).toHaveAttribute('src', 'https://cdn.example/cover.jpg');
    fireEvent.error(container.querySelector('img')!);
    expect(container.querySelector('img')?.getAttribute('src')).toMatch(/default-cover\.jpg$/);
    expect(screen.queryByTestId(/^cover-/)).toBeNull();
    expect(screen.getByText(i18n.t('library.playlistSongCount', { count: 40 }))).toBeInTheDocument();
  });

  it('falls back to the first cover with fewer than four songs, and never reads "0 minutes"', () => {
    render(<LibraryCollectionHeader collection={{ title: 'Cloud', coverUrl: null, trackCount: 2 }} tracks={tracks(2, 5)} />);
    expect(screen.getAllByTestId(/^cover-/).map(node => node.dataset['testid'])).toEqual(['cover-t0']);
    expect(screen.getByText(`${i18n.t('library.playlistSongCount', { count: 2 })} · ${i18n.t('library.totalMinutes', { count: 1 })}`)).toBeInTheDocument();
  });

  it('renders loading progress inside the header text column and hides incomplete duration while loading', () => {
    const { container } = render(
      <LibraryCollectionHeader
        collection={{ title: 'Cloud', coverUrl: null, trackCount: 2 }}
        tracks={tracks(2, 200)}
        progress={{ label: 'Loading metadata', loaded: 2, total: 10 }}
      />,
    );
    const bar = screen.getByRole('progressbar', { name: 'Loading metadata' });
    expect(bar).toHaveAttribute('aria-valuenow', '2');
    expect(bar).toHaveAttribute('aria-valuemax', '10');
    expect(screen.getByText('2/10')).toBeInTheDocument();
    expect(container.querySelector('.library-collection-header__text .library-collection-header__progress')).toBeInTheDocument();
    expect(screen.getByText(i18n.t('library.playlistSongCount', { count: 2 }))).toBeInTheDocument();
    expect(screen.queryByText(/·/)).toBeNull();
    expect(container.querySelector('[title]')).toBeNull();
  });

  it('shows the player artwork and omits "0 songs" during a cold-start load', () => {
    const { container } = render(
      <LibraryCollectionHeader
        collection={{ title: 'Cloud', coverUrl: null, trackCount: 0 }}
        tracks={[]}
        progress={{ label: 'Loading metadata', loaded: 0, total: 123 }}
      />,
    );
    expect(container.querySelector('.library-collection-header__art img')?.getAttribute('src')).toMatch(/default-cover\.jpg$/);
    expect(container.querySelector('.library-collection-header__details')).toBeNull();
    expect(screen.getByText('0/123')).toBeInTheDocument();
    expect(screen.getByRole('progressbar')).toHaveAttribute('aria-valuenow', '0');
  });
});

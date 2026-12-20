import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import LibraryTrackRow from '@/components/library/LibraryTrackRow';
import type { OnlineProgressEntry } from '@/types/onlineProgress';
import { themeManager } from '@/services/themes/themeManager';

vi.mock('@/components/TrackCover', () => ({ default: () => <div data-testid="cover" /> }));
function setup(selecting = false, available = true, current: { isCurrentTrack?: boolean; nowPlayingAnimated?: boolean; download?: OnlineProgressEntry } = {}) {
  const onTrackSelect = vi.fn();
  const onToggleSelect = vi.fn();
  const onOpenMenu = vi.fn();
  const rendered = render(<LibraryTrackRow
    track={{ id: 'track', title: 'A Song', artist: 'Artist', album: 'Album', duration: 60, audioUrl: '', available }}
    filteredIndex={8} realTrackIndex={12} isCurrentTrack={current.isCurrentTrack ?? false} isSelecting={selecting}
    nowPlayingAnimated={current.nowPlayingAnimated ?? false} download={current.download}
    isSelected={false} isDragged={false} hasMenu canReorder={!selecting} shouldShowAnimation={false}
    colors={themeManager.getCurrentTheme().colors} onTrackSelect={onTrackSelect}
    onToggleSelect={onToggleSelect} onOpenMenu={onOpenMenu} onDragStart={vi.fn()}
    onDragOver={vi.fn()} onDrop={vi.fn()} onDragEnd={vi.fn()} />);
  return { ...rendered, onTrackSelect, onToggleSelect, onOpenMenu };
}
describe('song row interactions', () => {
  it('keeps one set of responsive fields inside the same clickable song row', () => {
    const { container, onTrackSelect } = setup();
    fireEvent.click(screen.getByText('Album'));
    expect(onTrackSelect).toHaveBeenCalledWith(12);
    expect(container.firstElementChild?.children).toHaveLength(2);
    expect(container.querySelector('.library-track-row__time')).toHaveTextContent('1:00');
    expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();
    expect(container.querySelector('.library-track-row__subtitle')).toHaveTextContent('Artist — Album');
    expect(screen.getByText('Artist')).toHaveClass('library-track-artist');
    expect(screen.getByText('Album')).toHaveClass('library-track-album');
  });
  it('uses the duration cell for active downloads only, with selection taking priority', () => {
    const download = { type: 'download', percent: 37 } as const;
    const row = setup(false, true, { download });
    const time = row.container.querySelector('.library-track-row__time');
    const ring = screen.getByRole('progressbar');
    expect(time).toContainElement(ring);
    expect(ring).toHaveAttribute('aria-valuenow', '37');
    expect(time).not.toHaveTextContent('1:00');
    row.unmount();

    const selection = setup(true, true, { download });
    expect(screen.getByRole('checkbox')).toBeInTheDocument();
    expect(screen.queryByRole('progressbar')).toBeNull();
    selection.unmount();

    const done = setup(false, true, { download: { ...download, status: 'completed' } });
    expect(done.container.querySelector('.library-track-row__time')).toHaveTextContent('1:00');
    expect(screen.queryByRole('progressbar')).toBeNull();
  });

  it('marks the current song with bars on its cover that move only while it plays', () => {
    const paused = setup(false, true, { isCurrentTrack: true });
    expect(paused.container.firstElementChild).toHaveAttribute('data-current', 'true');
    expect(paused.container.querySelector('.now-playing-bars')).not.toHaveClass('now-playing-bars--animated');
    paused.unmount();
    const playing = setup(false, true, { isCurrentTrack: true, nowPlayingAnimated: true });
    expect(playing.container.querySelector('.now-playing-bars')).toHaveClass('now-playing-bars--animated');
    playing.unmount();
    const other = setup();
    expect(other.container.firstElementChild).not.toHaveAttribute('data-current');
    expect(other.container.querySelector('.now-playing-bars')).toBeNull();
  });
  it('opens the right-click menu without playing or showing a more button', () => {
    const { container, onOpenMenu, onTrackSelect } = setup();
    fireEvent.contextMenu(container.firstElementChild!, { clientX: 40, clientY: 50 });
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(onOpenMenu).toHaveBeenCalledOnce();
    expect(onTrackSelect).not.toHaveBeenCalled();
  });
  it('lets unavailable songs be selected for removal and never plays during selection', () => {
    const { container, onToggleSelect, onTrackSelect } = setup(true, false);
    const checkbox = screen.getByRole('checkbox');
    expect(container.firstElementChild?.lastElementChild).toContainElement(checkbox);
    expect(container.querySelector('.library-track-row__time')).toBeNull();
    fireEvent.click(screen.getByTestId('cover'));
    fireEvent.click(screen.getByText('A Song'));
    fireEvent.click(screen.getByText('radio_button_unchecked'));
    fireEvent.click(checkbox);
    expect(onToggleSelect.mock.calls).toEqual([['track'], ['track'], ['track'], ['track']]);
    expect(onTrackSelect).not.toHaveBeenCalled();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
  });
  it('supports keyboard playback and a keyboard menu', () => {
    const { container, onTrackSelect, onOpenMenu } = setup();
    fireEvent.keyDown(container.firstElementChild!, { key: 'Enter' });
    fireEvent.keyDown(container.firstElementChild!, { key: 'F10', shiftKey: true });
    expect(onTrackSelect).toHaveBeenCalledOnce();
    expect(onOpenMenu).toHaveBeenCalledOnce();
  });
  it('leaves modified Enter and Space to the global shortcuts', () => {
    // Regression: a clicked row keeps focus, and Cmd+Enter (focus mode) or Space
    // (play/pause) must not also replay the row.
    const { container, onTrackSelect } = setup();
    const row = container.firstElementChild!;
    fireEvent.keyDown(row, { key: 'Enter', metaKey: true });
    fireEvent.keyDown(row, { key: 'Enter', ctrlKey: true });
    fireEvent.keyDown(row, { key: 'Enter', altKey: true });
    fireEvent.keyDown(row, { key: 'Enter', shiftKey: true });
    fireEvent.keyDown(row, { key: ' ' });
    expect(onTrackSelect).not.toHaveBeenCalled();
  });
});

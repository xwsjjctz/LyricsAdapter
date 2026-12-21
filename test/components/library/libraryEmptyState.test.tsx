import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import LibraryEmptyState from '@/components/library/LibraryEmptyState';
import LibraryView from '@/components/library/LibraryView';
import LibraryWallView from '@/components/library/LibraryWallView';
import WallCloudGuide from '@/components/wall/WallCloudGuide';
import WallWelcome from '@/components/wall/WallWelcome';
import { commandPalette } from '@/hooks/useCommandPalette';
import { shortcutManager } from '@/services/shortcuts';
import i18n from '@/services/i18n';
import { createLibraryState, LibraryStateProvider } from '@/stores/libraryState';
import type { LibrarySlot, SlotId, Track } from '@/types';

const originalResizeObserver = globalThis.ResizeObserver;

beforeAll(() => {
  globalThis.ResizeObserver = class {
    observe() {}
    disconnect() {}
    unobserve() {}
  } as unknown as typeof ResizeObserver;
});

afterAll(() => {
  globalThis.ResizeObserver = originalResizeObserver;
});

beforeEach(() => {
  shortcutManager.resetAllToDefaults();
  commandPalette.close();
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

const sampleTracks: Track[] = [
  { id: 't1', title: 'Song One', artist: 'Artist A', album: 'Album A', duration: 180, audioUrl: '' },
];

function renderListView(
  viewSlot: SlotId,
  props: Partial<React.ComponentProps<typeof LibraryView>> = {},
  activeSlotId: SlotId = 'local',
  filterType: LibrarySlot['filterType'] = 'default',
) {
  const store = createLibraryState();
  store.setState(prev => ({
    ...prev,
    viewSlot,
    activeSlotId,
    slots: {
      ...prev.slots,
      [viewSlot]: {
        ...prev.slots[viewSlot],
        filterType,
      },
    },
  }));
  return render(
    <LibraryStateProvider value={store}>
      <LibraryView
        tracks={[]}
        onTrackSelect={vi.fn()}
        onRemoveTrack={vi.fn()}
        onSwitchSlot={vi.fn().mockResolvedValue(undefined)}
        onCategoryChange={vi.fn()}
        {...props}
      />
    </LibraryStateProvider>,
  );
}

describe('LibraryEmptyState, WallWelcome and WallCloudGuide', () => {
  it('renders WallWelcome with primary/secondary import actions, shortcuts and no title attributes', () => {
    const onImport = vi.fn();
    const onImportFolder = vi.fn();
    const { container } = render(<WallWelcome onImport={onImport} onImportFolder={onImportFolder} />);

    expect(screen.getByTestId('wall-welcome')).toBeInTheDocument();
    const buttons = screen.getAllByRole('button');
    expect(buttons).toHaveLength(2);
    expect(buttons[0]).toHaveClass('empty-state__btn--primary');
    expect(buttons[1]).toHaveClass('empty-state__btn--secondary');
    expect(container.querySelector('[title]')).toBeNull();

    fireEvent.click(buttons[0]!);
    fireEvent.click(buttons[1]!);
    expect(onImport).toHaveBeenCalledTimes(1);
    expect(onImportFolder).toHaveBeenCalledTimes(1);
    expect(container.querySelectorAll('.empty-state__key-row')).toHaveLength(3);
  });

  it('renders WallCloudGuide with two equal peer choice cards instead of primary/secondary buttons', () => {
    const onDrive = vi.fn();
    const onWebdav = vi.fn();
    const { container } = render(<WallCloudGuide onConfigureDrive={onDrive} onConfigureWebdav={onWebdav} />);

    expect(screen.getByTestId('wall-cloud-guide')).toBeInTheDocument();
    const choices = container.querySelectorAll<HTMLButtonElement>('.empty-state__choice');
    expect(choices).toHaveLength(2);
    expect(container.querySelector('.empty-state__btn--primary')).toBeNull();
    expect(container.querySelector('[title]')).toBeNull();

    fireEvent.click(choices[0]!);
    fireEvent.click(choices[1]!);
    expect(onDrive).toHaveBeenCalledTimes(1);
    expect(onWebdav).toHaveBeenCalledTimes(1);
  });

  it('supports compact and busy action states on LibraryEmptyState', () => {
    const onRetry = vi.fn();
    const { container } = render(
      <LibraryEmptyState
        compact
        icon="queue_music"
        title="Empty"
        actions={[{ label: 'Retry', icon: 'refresh', busy: true, onClick: onRetry }]}
      />,
    );
    expect(container.querySelector('.empty-state--compact')).toBeInTheDocument();
    const button = screen.getByRole('button', { name: /Retry/ });
    expect(button).toBeDisabled();
    expect(button).toHaveAttribute('aria-busy', 'true');
    expect(container.querySelector('.empty-state__icon--spin')).toBeInTheDocument();
  });
});

describe('LibraryView unified empty states', () => {
  it('hides the table header and floating locate button on an empty cloud slot', () => {
    const { container } = renderListView(
      'cloud',
      {
        currentTrackId: 'local-track-1',
      },
      'local',
    );

    expect(screen.getByTestId('library-cloud-empty')).toBeInTheDocument();
    expect(container.querySelector('.library-empty-stage')).toBeInTheDocument();
    expect(container.querySelector('.library-track-header')).toBeNull();
    expect(container.querySelector('.library-locate-fab')).toBeNull();
  });

  it('renders configured-empty cloud actions and online search trigger in list view', async () => {
    const onRefreshCloud = vi.fn().mockResolvedValue(undefined);
    const onOpenSettings = vi.fn();
    renderListView('cloud', { onRefreshCloud, onOpenSettings });
    expect(screen.getByTestId('library-cloud-empty')).toBeInTheDocument();
    const [refreshButton, settingsButton] = screen.getAllByRole('button');
    await act(async () => {
      fireEvent.click(refreshButton!);
    });
    fireEvent.click(settingsButton!);
    expect(onRefreshCloud).toHaveBeenCalledTimes(1);
    expect(onOpenSettings).toHaveBeenCalledTimes(1);

    cleanup();
    renderListView('online');
    expect(screen.getByTestId('library-online-empty')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button'));
    expect(commandPalette.getState().open).toBe(true);
    expect(commandPalette.getState().mode).toBe('library');
  });

  it('hides the table header in artist/album filter view when no category is selected', () => {
    const { container } = renderListView('local', { tracks: sampleTracks }, 'local', 'artist');
    expect(container.querySelector('.library-track-header')).toBeNull();
    expect(container.querySelector('.library-empty-stage')).toBeInTheDocument();
    expect(container.querySelector('.empty-state--compact')).toBeInTheDocument();
  });

  it('keeps the table header and floating locate button visible when tracks are present', () => {
    const { container } = renderListView(
      'cloud',
      { tracks: sampleTracks, currentTrackId: 'local-track-1' },
      'local',
    );
    expect(container.querySelector('.library-track-header')).toBeInTheDocument();
    const fab = container.querySelector('.library-locate-fab');
    expect(fab).toBeInTheDocument();
    expect(fab).toHaveClass('right-16', 'sm:right-6');
    expect(fab).not.toHaveClass('right-28');
  });

  it('shares the wall toolbar and selection marks without replacing the locate button', () => {
    const { container } = renderListView('local', { tracks: sampleTracks, currentTrackId: 'other' }, 'online');
    const locate = () => container.querySelector('.library-locate-fab');
    const time = () => container.querySelector('.library-track-row__time');
    expect(locate()).toBeInTheDocument();
    expect(time()).toHaveTextContent('3:00');
    fireEvent.contextMenu(container.querySelector('.library-track-row')!);
    fireEvent.click(screen.getByRole('menuitem', { name: i18n.t('library.selectMultiple') }));

    expect(locate()).toBeInTheDocument();
    expect(time()).toBeNull();
    const toolbar = screen.getByRole('toolbar', { name: i18n.t('library.selectMultiple') });
    expect(toolbar).toHaveClass('wall-selection-bar');
    expect(container.querySelector('.track-selection-mark')).toHaveTextContent('check_circle');
    expect(screen.queryByText(i18n.t('library.timeCol'))).toBeNull();
    const remove = screen.getByRole('button', { name: i18n.t('library.removeSelected') });
    expect(toolbar).toContainElement(remove);
    expect(remove).toBeEnabled();
    fireEvent.click(screen.getByRole('checkbox'));
    expect(remove).toBeDisabled();
    expect(container.querySelector('.track-selection-mark')).toHaveTextContent('radio_button_unchecked');
    fireEvent.click(screen.getByRole('button', { name: i18n.t('common.done') }));
    expect(toolbar).not.toBeInTheDocument();
    expect(screen.queryByRole('checkbox')).toBeNull();
    expect(time()).toHaveTextContent('3:00');
    expect(locate()).toBeInTheDocument();
  });

  it('renders collection header progress and suppresses the empty state while cloud metadata is loading at 0 tracks', () => {
    const { container } = renderListView(
      'cloud',
      {
        tracks: [],
        collection: { title: 'Cloud', coverUrl: null, trackCount: 0 },
        cloudLoadProgress: { loaded: 0, total: 123 },
      },
      'local',
    );

    expect(container.querySelector('.library-collection-header .library-collection-header__progress')).toBeInTheDocument();
    expect(screen.getByText('0/123')).toBeInTheDocument();
    expect(screen.getByTestId('library-loading-stage')).toHaveAttribute('aria-busy', 'true');
    expect(screen.queryByTestId('library-cloud-empty')).toBeNull();
    expect(screen.queryByTestId('wall-cloud-guide')).toBeNull();
    expect(container.querySelector('.library-track-header')).toBeNull();
    // Only one progress status (inside the header, not duplicated above it).
    expect(screen.getAllByRole('status')).toHaveLength(1);
  });

  it('falls back to the top progress bar in artist/album filter view where no collection header exists', () => {
    const { container } = renderListView(
      'cloud',
      {
        tracks: sampleTracks,
        collection: { title: 'Cloud', coverUrl: null, trackCount: 1 },
        cloudLoadProgress: { loaded: 1, total: 10 },
      },
      'local',
      'artist',
    );

    expect(container.querySelector('.library-collection-header')).toBeNull();
    expect(screen.getByRole('status')).toHaveTextContent('1/10');
  });
});

describe('LibraryWallView unified empty states', () => {
  const baseWallProps = {
    tracks: [],
    sourceKey: 'cloud',
    onTrackSelect: vi.fn(),
    onRemoveTrack: vi.fn(),
  };

  it('suppresses the cloud empty state in poster wall view while metadata is loading at 0 tracks', () => {
    const { container } = render(
      <LibraryWallView
        {...baseWallProps}
        dataSource="cloud"
        loadProgress={{ loaded: 0, total: 123 }}
      />,
    );

    expect(screen.queryByTestId('wall-cloud-empty')).toBeNull();
    expect(screen.queryByTestId('wall-cloud-guide')).toBeNull();
    expect(container.querySelector('.poster-wall')).toHaveAttribute('aria-busy', 'true');
    expect(container.querySelector('.wall-status-pill')).toHaveTextContent('0/123');
  });

  it('keeps local welcome import actions rendered and disabled when importDisabled is true', () => {
    render(
      <LibraryWallView
        {...baseWallProps}
        sourceKey="local"
        dataSource="local"
        importDisabled
        onImportClick={vi.fn()}
        onImportFolderClick={vi.fn()}
      />,
    );
    expect(screen.getByTestId('wall-welcome')).toBeInTheDocument();
    const buttons = screen.getAllByRole('button');
    expect(buttons).toHaveLength(2);
    expect(buttons[0]).toBeDisabled();
    expect(buttons[1]).toBeDisabled();
  });

  it('shows configured cloud empty state with refresh/settings instead of noTracksImported', async () => {
    const onRefreshCloud = vi.fn().mockResolvedValue(undefined);
    const onOpenSettings = vi.fn();
    render(
      <LibraryWallView
        {...baseWallProps}
        dataSource="cloud"
        onRefreshCloud={onRefreshCloud}
        onOpenSettings={onOpenSettings}
      />,
    );

    expect(screen.getByTestId('wall-cloud-empty')).toBeInTheDocument();
    expect(screen.queryByText('library.noTracksImported')).toBeNull();
    const [refreshButton, settingsButton] = screen.getAllByRole('button');
    await act(async () => {
      fireEvent.click(refreshButton!);
    });
    fireEvent.click(settingsButton!);
    expect(onRefreshCloud).toHaveBeenCalledTimes(1);
    expect(onOpenSettings).toHaveBeenCalledTimes(1);
  });

  it('renders online empty state with palette trigger and empty playlist prompt', () => {
    render(<LibraryWallView {...baseWallProps} sourceKey="online" dataSource="online" />);
    expect(screen.getByTestId('wall-online-empty')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button'));
    expect(commandPalette.getState().open).toBe(true);

    cleanup();
    render(<LibraryWallView {...baseWallProps} sourceKey="playlist:1" dataSource="playlist" />);
    expect(screen.getByTestId('wall-playlist-empty')).toBeInTheDocument();
  });
});

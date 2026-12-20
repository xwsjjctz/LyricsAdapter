import { act, fireEvent, render, screen, within } from '@testing-library/react';
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '@/types';

type Tween = { targets: HTMLElement[]; vars: { onComplete?: () => void; opacity?: number } };
const gsapMock = vi.hoisted(() => {
  const calls: { to: Tween[]; fromTo: Tween[] } = { to: [], fromTo: [] };
  return {
    calls,
    gsap: {
      to: vi.fn((targets: HTMLElement[], vars: Tween['vars']) => { calls.to.push({ targets, vars }); }),
      fromTo: vi.fn((targets: HTMLElement[], _from: unknown, vars: Tween['vars']) => { calls.fromTo.push({ targets, vars }); }),
      set: vi.fn(),
      killTweensOf: vi.fn(),
    },
  };
});

vi.mock('gsap', () => ({ gsap: gsapMock.gsap }));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, values?: Record<string, string>) =>
      values && 'title' in values && 'artist' in values ? `${values['title']} / ${values['artist']}` : key,
  }),
}));

import PosterWall from '@/components/wall/PosterWall';

const track = (id: string): Track => ({ id, title: `Song ${id}`, artist: 'Artist', album: 'Album', duration: 60, audioUrl: '' });
const local = ['a', 'b', 'c', 'd'].map(track);
const online = ['x', 'y'].map(track);

const size = { width: 1200, height: 800 };
const originalResizeObserver = globalThis.ResizeObserver;

beforeAll(() => {
  globalThis.ResizeObserver = class { observe() {} disconnect() {} unobserve() {} } as unknown as typeof ResizeObserver;
  Object.defineProperty(HTMLElement.prototype, 'clientWidth', { configurable: true, get: () => size.width });
  Object.defineProperty(HTMLElement.prototype, 'clientHeight', { configurable: true, get: () => size.height });
});

afterAll(() => {
  globalThis.ResizeObserver = originalResizeObserver;
});

beforeEach(() => {
  gsapMock.calls.to.length = 0;
  gsapMock.calls.fromTo.length = 0;
  gsapMock.gsap.set.mockClear();
  window.matchMedia = vi.fn().mockReturnValue({ matches: false }) as unknown as typeof window.matchMedia;
});

function renderWall(props: Partial<React.ComponentProps<typeof PosterWall>> = {}) {
  const onTrackSelect = vi.fn();
  const base = {
    tracks: local, sourceKey: 'local', emptyLabel: 'empty', loadingLabel: 'loading',
    onTrackSelect, hasMenu: () => true, onOpenMenu: vi.fn(),
  };
  const view = render(<PosterWall {...base} {...props} />);
  return { ...view, onTrackSelect, rerenderWall: (next: Partial<React.ComponentProps<typeof PosterWall>>) => view.rerender(<PosterWall {...base} {...props} {...next} />) };
}

const tileNames = () => screen.getAllByRole('button').map(tile => tile.getAttribute('aria-label'));

describe('PosterWall', () => {
  it('shows each download on its own cover and keeps cover playback working', () => {
    const qq = { ...track('online-qq-123'), songmid: '123', source: 'qq' as const };
    const netease = { ...track('online-netease-123'), songmid: '123', source: 'netease' as const };
    const { rerenderWall, onTrackSelect } = renderWall({ tracks: [qq, netease], downloadProgress: {
      [qq.id]: { type: 'download', percent: 37 },
      [netease.id]: { type: 'download', percent: 82 },
    } });
    const qqTile = screen.getByRole('button', { name: `Song ${qq.id} / Artist` });
    const neteaseTile = screen.getByRole('button', { name: `Song ${netease.id} / Artist` });
    expect(within(qqTile).getByRole('progressbar')).toHaveAttribute('aria-valuenow', '37');
    expect(within(neteaseTile).getByRole('progressbar')).toHaveAttribute('aria-valuenow', '82');
    const ring = within(qqTile).getByRole('progressbar');
    expect(ring.querySelector('.track-download__fill')).toHaveAttribute('stroke-dashoffset', '63');
    expect(ring.textContent).toBe('');
    expect(screen.queryByRole('status')).toBeNull();
    fireEvent.click(qqTile);
    expect(onTrackSelect).toHaveBeenCalledWith(0);

    rerenderWall({ downloadProgress: {
      [qq.id]: { type: 'download', percent: 100, phase: 'saving' },
      [netease.id]: { type: 'download', percent: 0, status: 'error' },
    } });
    expect(within(qqTile).getByRole('progressbar')).not.toHaveAttribute('aria-valuenow');
    expect(within(qqTile).getByRole('progressbar')).toHaveAccessibleName(/wall.download.saving/);
    expect(within(neteaseTile).queryByRole('progressbar')).toBeNull();
    expect(screen.getByRole('status')).toHaveTextContent('notifications.downloadFailed');
    rerenderWall({ downloadProgress: { [qq.id]: { type: 'download', percent: 100, status: 'completed' } } });
    expect(within(qqTile).queryByRole('progressbar')).toBeNull();
    expect(screen.getByRole('status')).toHaveTextContent('notifications.downloadComplete');
    expect(within(neteaseTile).queryByRole('status')).toBeNull();
    rerenderWall({ downloadProgress: { [qq.id]: { type: 'upload', percent: 25 } } });
    expect(screen.queryByRole('progressbar')).toBeNull();
  });

  it('renders a tile per track and plays the clicked one', () => {
    const { onTrackSelect } = renderWall();
    expect(tileNames()).toEqual(local.map(t => `${t.title} / Artist`));
    fireEvent.click(screen.getByRole('button', { name: 'Song c / Artist' }));
    expect(onTrackSelect).toHaveBeenCalledWith(2);
  });

  it('keeps settled tiles in place as tracks are added', () => {
    // 1200px is 12 cells wide; its first three six-cell bands hold 30 covers. Full bands
    // never change, so appending tracks may only reshape the tail below them.
    const settled = 30;
    // Tall enough that the wall renders every band instead of only the visible window.
    size.height = 3000;
    try {
      const songs = Array.from({ length: settled + 4 }, (_, index) => track(`added-${index}`));
      const { rerenderWall, onTrackSelect } = renderWall({ tracks: songs.slice(0, settled + 2) });
      const geometry = () => screen.getAllByRole('button').slice(0, settled)
        .map(tile => [tile.style.transform, tile.style.width, tile.style.height]);
      const before = geometry();
      // Covers come in several sizes, so an unchanged geometry is not a uniform grid.
      expect(new Set(before.map(([, width]) => width)).size).toBeGreaterThan(1);

      for (const count of [settled + 3, settled + 4]) {
        rerenderWall({ tracks: songs.slice(0, count) });
        expect(geometry()).toEqual(before);
        expect(screen.getAllByRole('button')).toHaveLength(count);
      }
      fireEvent.click(screen.getByRole('button', { name: `Song added-${settled + 3} / Artist` }));
      expect(onTrackSelect).toHaveBeenCalledWith(settled + 3);
    } finally {
      size.height = 800;
    }
  });

  it('plays on plain Enter only, leaving Cmd+Enter and Space to global shortcuts', () => {
    const { onTrackSelect } = renderWall();
    const tile = screen.getByRole('button', { name: 'Song b / Artist' });
    fireEvent.keyDown(tile, { key: 'Enter', metaKey: true });
    fireEvent.keyDown(tile, { key: 'Enter', ctrlKey: true });
    fireEvent.keyDown(tile, { key: ' ' });
    expect(onTrackSelect).not.toHaveBeenCalled();
    fireEvent.keyDown(tile, { key: 'Enter' });
    expect(onTrackSelect).toHaveBeenCalledWith(1);
  });

  it('marks the playing track in place without moving any tile', () => {
    const { rerenderWall } = renderWall();
    const geometry = () => screen.getAllByRole('button').map(tile => [tile.style.transform, tile.style.width]);
    const before = geometry();
    rerenderWall({ currentTrackId: 'c' });
    expect(geometry()).toEqual(before);
    expect(tileNames()).toEqual(local.map(t => `${t.title} / Artist`));
    expect(screen.getByRole('button', { name: 'Song c / Artist' })).toHaveAttribute('aria-current', 'true');
    expect(screen.getAllByRole('button').filter(tile => tile.hasAttribute('aria-current'))).toHaveLength(1);
  });

  it('shows the first source without an entrance animation', () => {
    renderWall();
    expect(gsapMock.calls.fromTo).toHaveLength(0);
  });

  it('switches sources immediately without entrance or exit animation and allows playback', () => {
    const { rerenderWall, onTrackSelect } = renderWall();
    rerenderWall({ tracks: online, sourceKey: 'online' });

    expect(tileNames()).toEqual(online.map(t => `${t.title} / Artist`));
    expect(gsapMock.calls.to).toHaveLength(0);
    expect(gsapMock.calls.fromTo).toHaveLength(0);
    fireEvent.click(screen.getByRole('button', { name: 'Song y / Artist' }));
    expect(onTrackSelect).toHaveBeenCalledWith(1);
  });

  it('follows rapid switches immediately without stale tiles or animation styles', () => {
    const { rerenderWall } = renderWall();
    rerenderWall({ tracks: online, sourceKey: 'online' });
    expect(tileNames()).toEqual(online.map(t => `${t.title} / Artist`));
    rerenderWall({ tracks: local, sourceKey: 'local' });
    expect(tileNames()).toEqual(local.map(t => `${t.title} / Artist`));
    expect(gsapMock.calls.to).toHaveLength(0);
    expect(gsapMock.calls.fromTo).toHaveLength(0);
    expect(gsapMock.gsap.set).not.toHaveBeenCalled();
  });

  it('shows a loading source directly when its tracks arrive', () => {
    const { rerenderWall } = renderWall();
    rerenderWall({ tracks: [], sourceKey: 'playlist:qq:1', loading: true });
    expect(screen.getByText('loading')).toBeInTheDocument();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();

    rerenderWall({ tracks: online, sourceKey: 'playlist:qq:1', loading: false });
    expect(gsapMock.calls.to).toHaveLength(0);
    expect(gsapMock.calls.fromTo).toHaveLength(0);
    expect(tileNames()).toHaveLength(online.length);
  });
  it('restores each source offset even when the lists have identical geometry', () => {
    const many = Array.from({ length: 60 }, (_, index) => track(`source-${index}`));
    const { container, rerenderWall } = renderWall({ tracks: many, restoreScrollTop: 400 });
    const wall = container.querySelector<HTMLElement>('.poster-wall')!;
    expect(wall.scrollTop).toBe(400);
    rerenderWall({ tracks: many, sourceKey: 'online', restoreScrollTop: 900 });
    expect(wall.scrollTop).toBe(900);
    rerenderWall({ tracks: many, sourceKey: 'local', restoreScrollTop: 400 });
    expect(wall.scrollTop).toBe(400);
  });
  it('keeps loading pages without a scroll while the wall ends within a viewport of the bottom', () => {
    const onLoadMore = vi.fn();
    const { rerenderWall } = renderWall({ tracks: online, hasMore: true, onLoadMore });
    expect(onLoadMore).toHaveBeenCalledTimes(1);

    rerenderWall({ tracks: online, hasMore: true, onLoadMore, loading: true });
    expect(onLoadMore).toHaveBeenCalledTimes(1);

    // The page landed while the user stayed at the bottom: fetch the next one.
    rerenderWall({ tracks: [...online, track('z')], hasMore: true, onLoadMore, loading: false });
    expect(onLoadMore).toHaveBeenCalledTimes(2);

    rerenderWall({ tracks: [...online, track('z'), track('w')], hasMore: false, onLoadMore });
    expect(onLoadMore).toHaveBeenCalledTimes(2);
  });

  it('does not retry a failed page on its own, only when the user scrolls', () => {
    const onLoadMore = vi.fn();
    const { container } = renderWall({ tracks: online, hasMore: true, onLoadMore, loadError: true });
    expect(onLoadMore).not.toHaveBeenCalled();

    vi.useFakeTimers();
    try {
      fireEvent.scroll(container.querySelector('.poster-wall')!);
      act(() => { vi.runAllTimers(); });
    } finally {
      vi.useRealTimers();
    }
    expect(onLoadMore).toHaveBeenCalledTimes(1);
  });

  it('toggles selection instead of playing while selecting', () => {
    const onToggleSelect = vi.fn();
    const { onTrackSelect } = renderWall({ selecting: true, selectedIds: new Set(['b']), onToggleSelect });
    const tiles = screen.getAllByRole('checkbox');
    expect(tiles).toHaveLength(local.length);
    expect(tiles[1]).toHaveAttribute('aria-checked', 'true');
    fireEvent.click(tiles[0]!);
    expect(onToggleSelect).toHaveBeenCalledWith(local[0]);
    expect(onTrackSelect).not.toHaveBeenCalled();
  });

  it('swaps two tiles when one is dropped onto the other', () => {
    const onSwap = vi.fn();
    renderWall({ onSwap });
    const tiles = screen.getAllByRole('button');
    expect(tiles[0]).toHaveAttribute('draggable', 'true');
    const dataTransfer = { setData: vi.fn(), effectAllowed: '', dropEffect: '' };
    fireEvent.dragStart(tiles[0]!, { dataTransfer });
    fireEvent.dragOver(tiles[2]!, { dataTransfer });
    expect(tiles[2]!.className).toContain('wall-tile--drag-target');
    fireEvent.drop(tiles[2]!, { dataTransfer });
    expect(onSwap).toHaveBeenCalledWith(0, 2);
  });

  it('does not offer dragging without a swap handler or while selecting', () => {
    const { rerenderWall } = renderWall();
    expect(screen.getAllByRole('button')[0]).toHaveAttribute('draggable', 'false');
    rerenderWall({ onSwap: vi.fn(), selecting: true, selectedIds: new Set() });
    expect(screen.getAllByRole('checkbox')[0]).toHaveAttribute('draggable', 'false');
  });
});

describe('PosterWall locating the playing tile', () => {
  const many = Array.from({ length: 60 }, (_, index) => track(`t${index}`));
  const setup = (props: Partial<React.ComponentProps<typeof PosterWall>> = {}) => {
    const scrollTo = vi.fn();
    HTMLElement.prototype.scrollTo = scrollTo as unknown as HTMLElement['scrollTo'];
    const view = renderWall({ tracks: many, sourceKey: 'many', ...props });
    return { ...view, scrollTo };
  };

  it('follows a track switch only when the playing tile is out of view', () => {
    const { rerenderWall, scrollTo } = setup({ currentTrackId: 't0', autoLocateToken: 0 });
    rerenderWall({ tracks: many, sourceKey: 'many', currentTrackId: 't1', autoLocateToken: 1 });
    expect(scrollTo).not.toHaveBeenCalled(); // Still on screen.

    rerenderWall({ tracks: many, sourceKey: 'many', currentTrackId: 't59', autoLocateToken: 2 });
    expect(scrollTo).toHaveBeenCalledTimes(1);
    const call = scrollTo.mock.calls[0]![0] as ScrollToOptions;
    expect(call.behavior).toBe('smooth');
    expect(call.top).toBeGreaterThan(0);
  });

  it('centres the playing tile for an explicit request and acknowledges it', () => {
    const onLocateRequestHandled = vi.fn();
    const { scrollTo } = setup({
      currentTrackId: 't40', locateRequest: { token: 7, smooth: true }, onLocateRequestHandled,
    });
    expect(scrollTo).toHaveBeenCalledWith(expect.objectContaining({ behavior: 'smooth' }));
    expect(onLocateRequestHandled).toHaveBeenCalledWith(7);
  });

  it('acknowledges a request even when the playing track is not in this list', () => {
    const onLocateRequestHandled = vi.fn();
    const { scrollTo } = setup({
      currentTrackId: 'elsewhere', locateRequest: { token: 3, smooth: false }, onLocateRequestHandled,
    });
    expect(scrollTo).not.toHaveBeenCalled();
    expect(onLocateRequestHandled).toHaveBeenCalledWith(3);
  });

  it('marks only the playing tile with the now-playing glow', () => {
    setup({ currentTrackId: 't0' });
    const current = document.querySelector('[aria-current="true"]');
    expect(current).toHaveClass('wall-tile--current');
    expect(current?.querySelector('.wall-glow')).toBeInTheDocument();
    expect(document.querySelectorAll('.wall-glow')).toHaveLength(1);
  });
});

describe('PosterWall remembering its scroll offset', () => {
  const many = Array.from({ length: 60 }, (_, index) => track(`r${index}`));
  const wallScroll = () => (document.querySelector('.poster-wall') as HTMLElement).scrollTop;

  it('reopens at the saved offset without locating the playing tile', () => {
    const scrollTo = vi.fn();
    HTMLElement.prototype.scrollTo = scrollTo as unknown as HTMLElement['scrollTo'];
    renderWall({ tracks: many, sourceKey: 'saved', currentTrackId: 'r59', restoreScrollTop: 900 });
    expect(wallScroll()).toBe(900);
    expect(scrollTo).not.toHaveBeenCalled();
  });

  it('waits for tracks and uses an offset restored after mount', () => {
    const { rerenderWall } = renderWall({ tracks: [], sourceKey: 'late', restoreScrollTop: 0 });
    rerenderWall({ tracks: [], sourceKey: 'late', restoreScrollTop: 700 });
    rerenderWall({ tracks: many, sourceKey: 'late', restoreScrollTop: 700 });
    expect(wallScroll()).toBe(700);
  });

  it('clamps a saved offset beyond the end', () => {
    renderWall({ tracks: many, sourceKey: 'clamp', restoreScrollTop: 999_999 });
    expect(wallScroll()).toBeGreaterThan(0);
    expect(wallScroll()).toBeLessThan(999_999);
  });

  it('lets a pending locate decide where the source opens', () => {
    const scrollTo = vi.fn();
    HTMLElement.prototype.scrollTo = scrollTo as unknown as HTMLElement['scrollTo'];
    renderWall({
      tracks: many, sourceKey: 'locate', currentTrackId: 'r50', restoreScrollTop: 300,
      locateRequest: { token: 1, smooth: false }, onLocateRequestHandled: vi.fn(),
    });
    expect(wallScroll()).not.toBe(300);
    expect(scrollTo).toHaveBeenCalledWith(expect.objectContaining({ behavior: 'auto' }));
  });

  it('reports user scrolling, not the reset to the top on entry', () => {
    const frames: FrameRequestCallback[] = [];
    vi.spyOn(window, 'requestAnimationFrame').mockImplementation(cb => { frames.push(cb); return frames.length; });
    const onScrollPositionChange = vi.fn();
    renderWall({ tracks: many, sourceKey: 'report', restoreScrollTop: 400, onScrollPositionChange });
    const wall = document.querySelector('.poster-wall') as HTMLElement;
    wall.scrollTop = 650;
    fireEvent.scroll(wall);
    act(() => frames.splice(0).forEach(cb => cb(0)));
    expect(onScrollPositionChange).toHaveBeenCalledWith(650);
    expect(onScrollPositionChange).not.toHaveBeenCalledWith(0);
    vi.restoreAllMocks();
  });
});

describe('PosterWall resizing', () => {
  it('keeps the songs at the viewport centre in place when the width changes', () => {
    const callbacks: ResizeObserverCallback[] = [];
    const original = globalThis.ResizeObserver;
    globalThis.ResizeObserver = class {
      constructor(callback: ResizeObserverCallback) { callbacks.push(callback); }
      observe() {} disconnect() {} unobserve() {}
    } as unknown as typeof ResizeObserver;
    try {
      const many = Array.from({ length: 60 }, (_, index) => track(`w${index}`));
      renderWall({ tracks: many, sourceKey: 'resize', restoreScrollTop: 1000 });
      const wall = document.querySelector('.poster-wall') as HTMLElement;
      expect(wall.scrollTop).toBe(1000);

      // Narrower by 5% with the same column count: every tile shrinks by 5%,
      // so the centre (1000 + 400) does too.
      size.width = 1140;
      act(() => callbacks.forEach(callback => callback([], {} as ResizeObserver)));
      expect(wall.scrollTop).toBeCloseTo((1000 + 400) * 0.95 - 400);

      // A height-only change does not move anything.
      const before = wall.scrollTop;
      size.height = 700;
      act(() => callbacks.forEach(callback => callback([], {} as ResizeObserver)));
      expect(wall.scrollTop).toBe(before);
    } finally {
      globalThis.ResizeObserver = original;
      size.width = 1200;
      size.height = 800;
    }
  });
});

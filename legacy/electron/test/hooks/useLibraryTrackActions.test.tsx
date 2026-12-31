import { act, renderHook } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
const translation = vi.hoisted(() => ({ contextFor: vi.fn(() => ({ canTranslate: true })), run: vi.fn(async () => {}) }));
vi.mock('@/hooks/useTrackTranslationActions', () => ({ useTrackTranslationActions: () => translation }));

import { buildRemovalIcon } from '@/services/covers/removalIcon';
vi.mock('@/services/covers/removalIcon', async importOriginal => ({
  ...await importOriginal<typeof import('@/services/covers/removalIcon')>(),
  buildRemovalIcon: vi.fn(async () => 'icon'),
}));

import { useLibraryTrackActions } from '@/hooks/useLibraryTrackActions';
import type { Track } from '@/types';

const makeTrack = (id: string): Track => ({ id, title: id, artist: 'A', album: 'B', duration: 60, audioUrl: '' });
const tracks = [makeTrack('a'), makeTrack('b'), makeTrack('c')];

function setup(overrides: Partial<Parameters<typeof useLibraryTrackActions>[0]> = {}) {
  const onRemoveTrack = vi.fn<(id: string) => Promise<void>>().mockResolvedValue(undefined);
  const onRemoveMultipleTracks = vi.fn<(ids: string[]) => Promise<void>>().mockResolvedValue(undefined);
  const hook = renderHook(props => useLibraryTrackActions(props), {
    initialProps: {
      tracks, listedTracks: tracks, dataSource: 'local' as const, filterType: 'default' as const,
      categorySelection: null, onRemoveTrack, onRemoveMultipleTracks, ...overrides,
    },
  });
  return { ...hook, onRemoveTrack, onRemoveMultipleTracks };
}

describe('useLibraryTrackActions', () => {
  it('uses the requested song, then up to three distinct selected covers for the native icon', async () => {
    const songs = ['outside', 'a', 'a', 'b', 'c', 'd'].map((cover, i) => ({
      ...makeTrack(String(i)), coverUrl: `cover://${cover}.jpg`,
    }));
    const { result } = setup({ tracks: songs, listedTracks: songs });
    act(() => result.current.handleTrackMenuAction(songs[3]!, 'remove'));
    await result.current.getRemovalIcon();
    expect(buildRemovalIcon).toHaveBeenLastCalledWith(['cover://b.jpg']);
    act(() => result.current.cancelDelete());

    act(() => result.current.handleTrackMenuAction(songs[1]!, 'select'));
    act(() => result.current.toggleSelectOne('2'));
    act(() => result.current.requestBatchDelete());
    await result.current.getRemovalIcon();
    expect(buildRemovalIcon).toHaveBeenLastCalledWith(['cover://a.jpg', 'cover://a.jpg']);
    act(() => result.current.cancelDelete());
    act(() => { for (const id of ['3', '4', '5']) result.current.toggleSelectOne(id); });
    act(() => result.current.requestBatchDelete());
    await result.current.getRemovalIcon();
    expect(buildRemovalIcon).toHaveBeenLastCalledWith(['cover://a.jpg', 'cover://b.jpg', 'cover://c.jpg']);
  });

  it('starts selection from the menu and batch-removes the selected tracks', async () => {
    const { result, onRemoveMultipleTracks } = setup();
    act(() => result.current.handleTrackMenuAction(tracks[0]!, 'select'));
    act(() => result.current.toggleSelectOne('c'));
    expect(result.current.isSelecting).toBe(true);
    expect([...result.current.selectedIds]).toEqual(['a', 'c']);

    act(() => result.current.requestBatchDelete());
    expect(result.current.deleteConfirm).toBe('batch');
    await act(() => result.current.confirmDelete());

    expect(onRemoveMultipleTracks).toHaveBeenCalledWith(['a', 'c']);
    expect(result.current.deleteConfirm).toBeNull();
    expect(result.current.isSelecting).toBe(false);
  });

  it('keeps the confirm open and reports failure when a single removal throws', async () => {
    const { result, onRemoveTrack } = setup();
    onRemoveTrack.mockRejectedValueOnce(new Error('disk'));
    act(() => result.current.handleTrackMenuAction(tracks[1]!, 'remove'));
    await act(() => result.current.confirmDelete());

    expect(onRemoveTrack).toHaveBeenCalledWith('b');
    expect(result.current.deleteConfirm).toBe('single');
    expect(result.current.removalError).toBe(true);
  });

  it('toggles select-all against the listed tracks and prunes ids that leave the list', () => {
    const { result, rerender } = setup();
    act(() => result.current.handleTrackMenuAction(tracks[0]!, 'select'));
    act(() => result.current.toggleSelectAll());
    expect(result.current.selectedIds.size).toBe(3);

    rerender({
      tracks, listedTracks: tracks.slice(0, 2), dataSource: 'local', filterType: 'default',
      categorySelection: null, onRemoveTrack: vi.fn(), onRemoveMultipleTracks: vi.fn(),
    });
    expect([...result.current.selectedIds]).toEqual(['a', 'b']);
  });
});


describe('library song translation routing', () => {
  it('targets the right-clicked song and keeps playback and selection unchanged', () => {
    const { result, onRemoveTrack } = setup();
    act(() => result.current.handleTrackMenuAction(tracks[1]!, 'translation:reload'));
    expect(translation.run).toHaveBeenCalledWith(tracks[1], 'reload');
    act(() => result.current.handleTrackMenuAction(tracks[2]!, 'translation:clear'));
    expect(translation.run).toHaveBeenCalledWith(tracks[2], 'clear');
    expect(result.current.isSelecting).toBe(false);
    expect(result.current.editingTrack).toBeNull();
    expect(onRemoveTrack).not.toHaveBeenCalled();
  });
});

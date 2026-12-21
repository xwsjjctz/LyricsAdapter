import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import LibraryCollectionTitle from '@/components/library/LibraryCollectionTitle';

const { popup, prepareCovers } = vi.hoisted(() => ({ popup: vi.fn(), prepareCovers: vi.fn() }));
vi.mock('@/services/nativeContextMenu', () => ({ getNativeCollectionMenu: () => ({ popup, prepareCovers }) }));

function setup() {
  const local = vi.fn();
  const playlist = vi.fn();
  const switcher = { activeId: 'source:local', items: [
    { id: 'source:local', name: 'Local', detail: '6 songs', icon: 'hard_drive', run: local },
    { id: 'playlist:one:123', name: 'Road trip', detail: '4 songs', icon: 'queue_music', coverUrl: 'cover://road', run: playlist },
  ] };
  const view = render(<LibraryCollectionTitle title="Local" switcher={switcher} />);
  const trigger = screen.getByRole('button');
  vi.spyOn(trigger, 'getBoundingClientRect').mockReturnValue(new DOMRect(35, 48, 108, 32));
  return { trigger, view, switcher, local, playlist };
}

describe('native library title picker', () => {
  beforeEach(() => {
    popup.mockReset();
    prepareCovers.mockReset().mockResolvedValue({ ok: true });
  });

  it('anchors below the title and sends only display data and stable ids', async () => {
    popup.mockResolvedValue({ ok: true, data: 'playlist:one:123' });
    const { trigger, playlist } = setup();
    fireEvent.pointerEnter(trigger);
    expect(prepareCovers).toHaveBeenCalledWith(['cover://road?size=192']);
    fireEvent.keyDown(trigger, { key: 'ArrowDown' });
    expect(popup).toHaveBeenCalledWith({
      kind: 'collection', x: 35, y: 86, activeId: 'source:local',
      items: [
        { id: 'source:local', name: 'Local', detail: '6 songs' },
        { id: 'playlist:one:123', name: 'Road trip', detail: '4 songs', cover: 'cover://road?size=192' },
      ],
    });
    expect(screen.queryByRole('menu')).toBeNull();
    await waitFor(() => expect(playlist).toHaveBeenCalledOnce());
    expect(trigger).toHaveAttribute('aria-expanded', 'false');
  });

  it.each([null, 'source:local', 'playlist:one:123'])('ignores dismissal, the current source and removed entries (%s)', async data => {
    popup.mockResolvedValue({ ok: true, data });
    const { trigger, view, switcher, local, playlist } = setup();
    fireEvent.click(trigger);
    view.rerender(<LibraryCollectionTitle title="Local" switcher={{ ...switcher, items: switcher.items.slice(0, 1) }} />);
    await waitFor(() => expect(trigger).toHaveAttribute('aria-expanded', 'false'));
    expect(local).not.toHaveBeenCalled();
    expect(playlist).not.toHaveBeenCalled();
    expect(screen.queryByRole('menu')).toBeNull();
  });

  it('keeps the web menu usable after a bridge failure', async () => {
    popup.mockRejectedValue(new Error('unavailable'));
    const { trigger, playlist } = setup();
    fireEvent.click(trigger);
    const item = await screen.findByRole('menuitemradio', { name: /Road trip/ });
    expect(item.querySelector('img')).toHaveAttribute('src', 'cover://road?size=64');
    fireEvent.click(item);
    expect(playlist).toHaveBeenCalledOnce();
  });
});

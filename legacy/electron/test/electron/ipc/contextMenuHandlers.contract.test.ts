// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { registerContextMenuHandlers } from '../../../electron/ipc/contextMenuHandlers';

const mocks = vi.hoisted(() => ({
  handle: vi.fn(), fromWebContents: vi.fn(), buildFromTemplate: vi.fn(), popup: vi.fn(),
  loadArtwork: vi.fn(), getMenuItemById: vi.fn(),
}));
vi.mock('../../../electron/services/artwork', () => ({
  loadArtwork: mocks.loadArtwork,
  loadDefaultArtwork: () => Buffer.from('default'),
}));
vi.mock('electron', () => ({
  nativeImage: {
    createFromBuffer: (bytes: Buffer) => ({
      isEmpty: () => false,
      toBitmap: () => Buffer.alloc(32 * 32 * 4, bytes.toString() === 'default' ? 128 : 255),
    }),
    createFromBitmap: (pixels: Buffer, options: { scaleFactor: number }) => ({ pixels, ...options }),
  },
  ipcMain: { handle: mocks.handle },
  BrowserWindow: { fromWebContents: mocks.fromWebContents },
  Menu: { buildFromTemplate: mocks.buildFromTemplate },
}));

const win = {};
const sender = { mainFrame: {}, getZoomFactor: () => 1.25 };
const event = { sender, senderFrame: sender.mainFrame };
const request = {
  x: 120.4, y: 80,
  items: [
    { kind: 'header', label: 'Download' },
    { kind: 'action', id: 'download:320', label: '320kbps' },
    { kind: 'separator' },
    { kind: 'action', id: 'remove', label: 'Remove' },
  ],
};
const collection = {
  kind: 'collection', activeId: 'playlist:online:1', x: 40, y: 90,
  items: [
    { id: 'source:local', name: 'Local', detail: '2 songs' },
    { id: 'playlist:online:1', name: 'R&B', detail: '8 songs', cover: 'https://example.org/a.jpg' },
  ],
};
interface TestIcon { pixels: Buffer; scaleFactor: number }
type Template = Array<{ type?: string; label?: string; checked?: boolean; icon?: TestIcon; click?: () => void }>;
function expectRoundedCover(icon: TestIcon | undefined, center: number) {
  expect(icon).toMatchObject({ width: 32, height: 32, scaleFactor: 2 });
  const pixel = (x: number, y: number) => icon!.pixels.subarray((y * 32 + x) * 4, (y * 32 + x + 1) * 4);
  for (const x of [0, 31]) {
    for (const y of [0, 31]) expect(pixel(x, y)).toEqual(Buffer.alloc(4));
  }
  expect(pixel(16, 16)).toEqual(Buffer.alloc(4, center));
  expect(pixel(16, 0)).toEqual(Buffer.alloc(4, center));
  expect(pixel(3, 0)[3]).toBeGreaterThan(0);
  expect(pixel(3, 0)[3]).toBeLessThan(center);
}
const prepare = (urls: string[], source: unknown = event) =>
  mocks.handle.mock.calls.filter(call => call[0] === 'ipc:contextMenu:prepareCovers').at(-1)![1](source, urls);
function setup(platform: NodeJS.Platform = 'darwin') {
  registerContextMenuHandlers(platform);
  return (payload: unknown, source: unknown = event) =>
    mocks.handle.mock.calls.filter(call => call[0] === 'ipc:contextMenu:popup').at(-1)![1](source, payload);
}
const template = () => mocks.buildFromTemplate.mock.calls.at(-1)![0] as Template;
const popupOptions = () => mocks.popup.mock.calls.at(-1)![0] as { x: number; y: number; window: unknown; callback: () => void };

beforeEach(() => {
  vi.clearAllMocks();
  mocks.fromWebContents.mockReturnValue(win);
  mocks.loadArtwork.mockResolvedValue(Buffer.from('cover'));
  mocks.buildFromTemplate.mockReturnValue({ popup: mocks.popup, getMenuItemById: mocks.getMenuItemById });
});

describe('native context menu', () => {
  it('keeps track actions macOS-only and rejects foreign frames and malformed items', async () => {
    expect((await setup('win32')(request)).ok).toBe(false);
    const invoke = setup();
    expect((await invoke(request, { sender, senderFrame: {} })).ok).toBe(false);
    expect((await invoke({ ...request, items: [] })).ok).toBe(false);
    expect((await invoke({ ...request, items: [{ kind: 'action', id: 'x', label: '' }] })).ok).toBe(false);
    expect((await invoke(collection, { sender, senderFrame: {} })).ok).toBe(false);
    expect((await invoke({ ...collection, items: request.items })).ok).toBe(false);
    expect(prepare(['file:///private/photo.jpg']).ok).toBe(false);
    expect(prepare(['cover://song'], { sender, senderFrame: {} }).ok).toBe(false);
    expect(mocks.loadArtwork).not.toHaveBeenCalled();
    expect((await setup('linux')(collection)).ok).toBe(false);
    expect(mocks.popup).not.toHaveBeenCalled();
  });

  it.each(['darwin', 'win32'] as const)('opens a checked collection menu below the zoomed title on %s', async platform => {
    const invoke = setup(platform);
    expect(prepare(['https://example.org/a.jpg']).ok).toBe(true);
    await Promise.resolve();
    const pending = invoke(collection);
    expect(mocks.loadArtwork).toHaveBeenCalledOnce();
    expectRoundedCover(template()[0]!.icon, 128);
    expectRoundedCover(template()[2]!.icon, 255);
    expect(popupOptions()).toMatchObject({ window: win, x: 50, y: 113 });
    expect(template().map(item => [item.type, item.label, item.checked])).toEqual([
      ['checkbox', 'Local · 2 songs', false],
      ['separator', undefined, undefined],
      ['checkbox', platform === 'win32' ? 'R&&B · 8 songs' : 'R&B · 8 songs', true],
    ]);
    popupOptions().callback();
    template()[0]!.click!();
    await expect(pending).resolves.toEqual({ ok: true, data: 'source:local' });
  });

  it('opens immediately and replaces a pending thumbnail on the matching menu item', async () => {
    const entry: { icon?: TestIcon } = {};
    mocks.getMenuItemById.mockReturnValue(entry);
    const pending = setup()(collection);
    expectRoundedCover(template()[2]!.icon, 128);
    await Promise.resolve();
    expect(mocks.getMenuItemById).toHaveBeenCalledWith('playlist:online:1');
    expectRoundedCover(entry.icon, 255);
    popupOptions().callback();
    await expect(pending).resolves.toEqual({ ok: true, data: null });
  });

  it('honours the native-glass opt-out so E2E keeps the web menu', async () => {
    const invoke = setup();
    vi.stubEnv('LYRICS_ADAPTER_DISABLE_NATIVE_GLASS', '1');
    try {
      expect((await invoke(request)).ok).toBe(false);
      expect((await invoke(collection)).ok).toBe(false);
    } finally {
      vi.unstubAllEnvs();
    }
    expect(mocks.popup).not.toHaveBeenCalled();
  });

  it('builds a system menu with headers and resolves with the clicked id', async () => {
    const pending = setup()(request);
    expect(template().map(item => [item.type, item.label])).toEqual([
      ['header', 'Download'], [undefined, '320kbps'], ['separator', undefined], [undefined, 'Remove'],
    ]);
    expect(popupOptions()).toMatchObject({ window: win, x: 120, y: 80 });
    popupOptions().callback();
    template()[3]!.click!();
    await expect(pending).resolves.toEqual({ ok: true, data: 'remove' });
  });

  it('resolves null when the menu is dismissed', async () => {
    const pending = setup()(request);
    popupOptions().callback();
    await expect(pending).resolves.toEqual({ ok: true, data: null });
  });
});

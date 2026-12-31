// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const electronMocks = vi.hoisted(() => ({
  createFromBuffer: vi.fn(),
  showMessageBox: vi.fn(),
  handle: vi.fn(),
  on: vi.fn(),
  removeListener: vi.fn(),
}));

vi.mock('electron', () => ({
  nativeImage: { createFromBuffer: electronMocks.createFromBuffer },
  dialog: { showMessageBox: electronMocks.showMessageBox },
  ipcMain: {
    handle: electronMocks.handle,
    on: electronMocks.on,
    removeListener: electronMocks.removeListener,
  },
}));

vi.mock('@/../electron/logger', () => ({
  logger: {
    warn: vi.fn(),
  },
}));

import { registerWindowControls } from '@/../electron/ipc/windowHandlers';

type Handler = (_event: unknown, ...args: unknown[]) => unknown;

function registeredHandler(channel: string): Handler {
  const match = electronMocks.handle.mock.calls.find(([name]) => name === channel);
  if (!match) throw new Error(`Missing handler for ${channel}`);
  return match[1] as Handler;
}

describe('native confirmations', () => {
  const win = { webContents: { mainFrame: {} }, isDestroyed: () => false, on: vi.fn() };
  const event = { sender: win.webContents, senderFrame: win.webContents.mainFrame };
  const request = {
    title: '从曲库移除？', message: '保留原始音频文件。', cancelTitle: '取消', confirmTitle: '移除', destructive: true,
  };
  beforeEach(() => {
    vi.stubEnv('LYRICS_ADAPTER_DISABLE_NATIVE_GLASS', '0');
    electronMocks.handle.mockReset();
    electronMocks.showMessageBox.mockReset();
    electronMocks.createFromBuffer.mockReset();
    registerWindowControls(win as never);
  });
  afterEach(() => vi.unstubAllEnvs());

  it('parents the sheet, defaults to cancellation and accepts only the explicit action', async () => {
    const confirm = registeredHandler('ipc:dialog:confirm');
    electronMocks.showMessageBox.mockResolvedValueOnce({ response: 0 }).mockResolvedValueOnce({ response: 1 });
    await expect(confirm(event, request)).resolves.toEqual({ ok: true, data: false });
    expect(electronMocks.showMessageBox).toHaveBeenCalledWith(win, expect.objectContaining({
      message: request.title, detail: request.message, buttons: ['取消', '移除'],
      type: 'warning', defaultId: 0, cancelId: 0,
    }));
    await expect(confirm(event, { ...request, destructive: false })).resolves.toEqual({ ok: true, data: true });
    expect(electronMocks.showMessageBox).toHaveBeenLastCalledWith(win, expect.objectContaining({ type: 'question' }));
  });

  it('uses the composited 2x cover instead of a second system warning icon', async () => {
    const icon = { isEmpty: () => false };
    const header = Buffer.from('89504e470d0a1a0a0000000d494844520000008000000080', 'hex');
    const iconPng = 'data:image/png;base64,' + header.toString('base64');
    electronMocks.createFromBuffer.mockReturnValue(icon);
    electronMocks.showMessageBox.mockResolvedValue({ response: 0 });
    const confirm = registeredHandler('ipc:dialog:confirm');
    await confirm(event, { ...request, iconPng });
    expect(electronMocks.createFromBuffer).toHaveBeenCalledWith(header, { scaleFactor: 2 });
    expect(electronMocks.showMessageBox).toHaveBeenCalledWith(win, expect.objectContaining({ icon, type: 'none' }));
    await expect(confirm(event, { ...request, iconPng: '/tmp/photo.png' })).resolves.toMatchObject({ ok: false });
    expect(electronMocks.showMessageBox).toHaveBeenCalledTimes(1);
  });

  it('rejects invalid senders and payloads, and honors the native UI opt-out', async () => {
    const confirm = registeredHandler('ipc:dialog:confirm');
    await expect(confirm({ ...event, senderFrame: {} }, request)).resolves.toMatchObject({ ok: false });
    await expect(confirm(event, { ...request, confirmTitle: '' })).resolves.toMatchObject({ ok: false });
    vi.stubEnv('LYRICS_ADAPTER_DISABLE_NATIVE_GLASS', '1');
    await expect(confirm(event, request)).resolves.toMatchObject({ ok: false });
    expect(electronMocks.showMessageBox).not.toHaveBeenCalled();
  });

  it('reports a platform failure separately from cancellation', async () => {
    electronMocks.showMessageBox.mockRejectedValueOnce(new Error('unavailable'));
    await expect(registeredHandler('ipc:dialog:confirm')(event, request)).resolves.toMatchObject({ ok: false });
  });
});

describe('window close persistence handshake', () => {
  beforeEach(() => {
    electronMocks.handle.mockReset();
    electronMocks.on.mockReset();
    electronMocks.removeListener.mockReset();
    vi.useFakeTimers();
  });
  afterEach(() => { vi.clearAllTimers(); vi.useRealTimers(); });

  it('closes an already-flushed title-bar request without requesting a second renderer flush', async () => {
    const listeners = new Map<string, (...args: unknown[]) => void>();
    const win = {
      close: vi.fn(),
      minimize: vi.fn(),
      maximize: vi.fn(),
      unmaximize: vi.fn(),
      isMaximized: vi.fn().mockReturnValue(false),
      isFullScreen: vi.fn().mockReturnValue(false),
      isDestroyed: vi.fn().mockReturnValue(false),
      on: vi.fn((event: string, listener: (...args: unknown[]) => void) => {
        listeners.set(event, listener);
      }),
      webContents: { send: vi.fn() },
    };

    registerWindowControls(win as never);
    await registeredHandler('window-close')({}, true);
    const closeEvent = { preventDefault: vi.fn() };
    listeners.get('close')?.(closeEvent);

    expect(win.close).toHaveBeenCalledTimes(1);
    expect(closeEvent.preventDefault).not.toHaveBeenCalled();
    expect(win.webContents.send).not.toHaveBeenCalledWith('window-before-close-flush');
  });

  it('keeps the renderer flush handshake for a native window close', () => {
    const listeners = new Map<string, (...args: unknown[]) => void>();
    const win = {
      close: vi.fn(),
      minimize: vi.fn(),
      maximize: vi.fn(),
      unmaximize: vi.fn(),
      isMaximized: vi.fn().mockReturnValue(false),
      isFullScreen: vi.fn().mockReturnValue(false),
      isDestroyed: vi.fn().mockReturnValue(false),
      on: vi.fn((event: string, listener: (...args: unknown[]) => void) => {
        listeners.set(event, listener);
      }),
      webContents: { send: vi.fn() },
    };

    registerWindowControls(win as never);
    const closeEvent = { preventDefault: vi.fn() };
    listeners.get('close')?.(closeEvent);

    expect(closeEvent.preventDefault).toHaveBeenCalledTimes(1);
    expect(win.webContents.send).toHaveBeenCalledWith('window-before-close-flush', expect.any(Number));
  });

  function updateFixture() {
    const listeners = new Map<string, (...args: unknown[]) => void>();
    const win = {
      close: vi.fn(), isDestroyed: () => false,
      on: (event: string, listener: (...args: unknown[]) => void) => listeners.set(event, listener),
      webContents: { send: vi.fn() },
    };
    const controls = registerWindowControls(win as never);
    const respond = (saved: boolean, sender = win.webContents, requestId?: number) => {
      const callback = electronMocks.on.mock.calls.at(-1)?.[1] as Handler;
      const id = requestId ?? win.webContents.send.mock.calls.at(-1)?.[1];
      callback({ sender }, saved, id);
    };
    return { win, controls, listeners, respond };
  }

  it('waits for the owning renderer to save, then permits the updater to close without another flush', async () => {
    const { win, controls, listeners, respond } = updateFixture();
    const ready = controls.prepareForUpdate();
    respond(true, { send: vi.fn() }); // Another renderer cannot acknowledge the player's save.
    expect(electronMocks.removeListener).not.toHaveBeenCalled();
    respond(true);
    await expect(ready).resolves.toBe(true);
    expect(win.close).not.toHaveBeenCalled();
    const event = { preventDefault: vi.fn() };
    listeners.get('close')?.(event);
    expect(event.preventDefault).not.toHaveBeenCalled();
    expect(win.webContents.send).toHaveBeenCalledTimes(1);
  });

  it('leaves the window open on save failure and supports retry', async () => {
    const { win, controls, respond } = updateFixture();
    const failed = controls.prepareForUpdate();
    respond(false);
    await expect(failed).resolves.toBe(false);
    expect(win.close).not.toHaveBeenCalled();
    const retry = controls.prepareForUpdate();
    respond(true);
    await expect(retry).resolves.toBe(true);
  });

  it('rejects a timed-out save and ignores its late reply during a subsequent attempt', async () => {
    const { win, controls, respond } = updateFixture();
    const failed = controls.prepareForUpdate();
    const oldId = win.webContents.send.mock.calls.at(-1)?.[1] as number;
    await vi.advanceTimersByTimeAsync(3000);
    await expect(failed).resolves.toBe(false);
    const retry = controls.prepareForUpdate();
    let ready = false;
    void retry.then(() => { ready = true; });
    respond(true, win.webContents, oldId);
    await Promise.resolve();
    expect(ready).toBe(false);
    respond(true);
    await expect(retry).resolves.toBe(true);
    expect(win.close).not.toHaveBeenCalled();
  });

  it('tells the renderer when the window is minimized or hidden, once per change', () => {
    const state = { visible: true, minimized: false };
    const listeners = new Map<string, (...args: unknown[]) => void>();
    const win = {
      isDestroyed: () => false,
      isVisible: () => state.visible,
      isMinimized: () => state.minimized,
      on: (event: string, listener: (...args: unknown[]) => void) => listeners.set(event, listener),
      webContents: { send: vi.fn() },
    };
    registerWindowControls(win as never);
    const visibilityMessages = () => win.webContents.send.mock.calls
      .filter(([channel]) => channel === 'window-visibility-changed')
      .map(([, visible]) => visible);

    state.minimized = true;
    listeners.get('minimize')?.();
    listeners.get('minimize')?.();
    state.minimized = false;
    listeners.get('restore')?.();
    state.visible = false;
    listeners.get('hide')?.();
    state.visible = true;
    listeners.get('show')?.();

    expect(visibilityMessages()).toEqual([false, true, false, true]);
  });

  it('restores the ordinary close handshake when update installation fails', async () => {
    const { controls, listeners, respond } = updateFixture();
    const ready = controls.prepareForUpdate();
    respond(true);
    await ready;
    controls.cancelUpdatePreparation();
    const event = { preventDefault: vi.fn() };
    listeners.get('close')?.(event);
    expect(event.preventDefault).toHaveBeenCalledTimes(1);
  });
});

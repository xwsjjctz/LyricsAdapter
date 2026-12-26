import { BrowserWindow, dialog, nativeImage, nativeTheme, type IpcMainEvent } from "electron";
import { z } from 'zod';
import { fail, ok, parsePayload } from './typedResult';
import { logger } from "../logger";
import { toggleWindowOrientation } from '../services/windowState';
import { handleIpc, onIpc, sendIpc } from './ipcMainTyped';
import { getWindowsTitleBarOverlay, isWindowChromeAppearance } from '../../src/shared/windowsChrome';

const buttonTitle = z.string().min(1).max(256);
const confirmation = z.object({
  title: z.string().min(1).max(2048),
  message: z.string().min(1).max(16384),
  confirmTitle: buttonTitle,
  cancelTitle: buttonTitle,
  destructive: z.boolean(),
  iconPng: z.string().max(128 * 1024).regex(/^data:image\/png;base64,[A-Za-z0-9+/=]+$/).optional(),
});

// Accept only a small, fixed-size raster from the renderer, not Electron's
// string icon option (which would let a page supply a local file path).
function confirmationIcon(dataUrl: string | undefined) {
  if (!dataUrl) return undefined;
  const png = Buffer.from(dataUrl.slice('data:image/png;base64,'.length), 'base64');
  if (png.length < 24 || png.toString('hex', 0, 8) !== '89504e470d0a1a0a'
    || png.toString('ascii', 12, 16) !== 'IHDR' || png.readUInt32BE(16) !== 128 || png.readUInt32BE(20) !== 128) {
    return undefined;
  }
  const icon = nativeImage.createFromBuffer(png, { scaleFactor: 2 });
  return icon.isEmpty() ? undefined : icon;
}

interface WindowControls {
  prepareForUpdate: () => Promise<boolean>;
  cancelUpdatePreparation: () => void;
}

export function registerWindowControls(win: BrowserWindow | null): WindowControls {
  let closeAllowed = false;
  let closeInProgress = false;
  let nextFlushId = 0;

  const requestRendererFlush = (closeAfterFlush: boolean): Promise<boolean> => {
    if (!win || win.isDestroyed() || closeInProgress) return Promise.resolve(false);
    if (closeAllowed) return Promise.resolve(true);
    closeInProgress = true;
    const targetWindow = win;
    const requestId = ++nextFlushId;
    return new Promise(resolve => {
      let settled = false;
      let unsubscribe = () => {};
      const finish = (saved: boolean) => {
        if (settled) return;
        settled = true;
        clearTimeout(timeout);
        unsubscribe();
        closeInProgress = false;
        // Ordinary close retains its existing best-effort policy. Updates require a successful save.
        closeAllowed = saved || closeAfterFlush;
        if (closeAfterFlush && !targetWindow.isDestroyed()) targetWindow.close();
        resolve(saved && !targetWindow.isDestroyed());
      };
      const onFlushed = (event: IpcMainEvent, saved: boolean, responseId: number) => {
        if (event.sender !== targetWindow.webContents || responseId !== requestId) return;
        if (saved !== true) logger.warn('[Window] Renderer close flush reported failure');
        finish(saved === true);
      };
      const timeout = setTimeout(() => {
        logger.warn('[Window] Renderer close flush timed out');
        finish(false);
      }, 3000);
      unsubscribe = onIpc('window-before-close-flush-done', onFlushed);
      try {
        sendIpc(targetWindow.webContents, 'window-before-close-flush', requestId);
      } catch (error) {
        logger.warn('[Window] Failed to request renderer flush:', error);
        finish(false);
      }
    });
  };

  handleIpc('ipc:dialog:confirm', async (event, payload: unknown) => {
    if (process.env['LYRICS_ADAPTER_DISABLE_NATIVE_GLASS'] === '1') return fail('Native dialogs disabled');
    if (!win || win.isDestroyed() || event.sender !== win.webContents || event.senderFrame !== event.sender.mainFrame) {
      return fail('Invalid window');
    }
    const request = parsePayload(confirmation, payload);
    if (!request.ok) return request;
    const { title, message, cancelTitle, confirmTitle, destructive } = request.data;
    try {
      const icon = confirmationIcon(request.data.iconPng);
      // A parent makes this a window-modal sheet on macOS. Its title bar is
      // hidden there, so put the question in the message, not just the title.
      const { response } = await dialog.showMessageBox(win, {
        type: icon ? 'none' : destructive ? 'warning' : 'question',
        ...(icon ? { icon } : {}),
        title, message: title, detail: message,
        buttons: [cancelTitle, confirmTitle],
        defaultId: 0, cancelId: 0, noLink: true,
      });
      return ok(response === 1);
    } catch (error) {
      logger.warn('[Window] Failed to show confirmation:', error);
      return fail('Native confirmation unavailable');
    }
  });

  handleIpc('window-minimize', async () => {
    if (win) {
      win.minimize();
    }
  });

  handleIpc('window-toggle-orientation', async () => {
    if (win) toggleWindowOrientation(win);
  });

  handleIpc('window-maximize', async () => {
    if (win) {
      if (win.isMaximized()) {
        win.unmaximize();
      } else {
        win.maximize();
      }
    }
  });

  handleIpc('window-close', async (_event, alreadyFlushed = false) => {
    if (win) {
      if (alreadyFlushed === true) {
        closeAllowed = true;
      }
      win.close();
    }
  });

  handleIpc('window-is-maximized', async () => {
    if (win) {
      return win.isMaximized();
    }
    return false;
  });

  handleIpc('window-is-fullscreen', async () => {
    if (win) {
      return win.isFullScreen();
    }
    return false;
  });

  handleIpc('window-set-chrome-appearance', async (_event, appearance) => {
    if (process.platform !== 'win32' || !win || win.isDestroyed() || !isWindowChromeAppearance(appearance)) return;
    // Mica tints from the system light/dark mode; follow the app theme instead
    // so a dark theme on a light desktop does not sit on a pale backdrop.
    nativeTheme.themeSource = appearance.theme;
    try {
      win.setTitleBarOverlay(getWindowsTitleBarOverlay(appearance.captions));
    } catch (error) {
      logger.warn('[Window] Failed to update title bar overlay:', error);
    }
  });

  if (win) {
    win.on('close', (event) => {
      if (closeAllowed) return;
      event.preventDefault();
      void requestRendererFlush(true);
    });

    win.on('closed', () => {
      closeAllowed = false;
      closeInProgress = false;
    });

    win.on('enter-full-screen', () => {
      if (win) sendIpc(win.webContents, 'fullscreen-changed', true);
    });
    win.on('leave-full-screen', () => {
      if (win) sendIpc(win.webContents, 'fullscreen-changed', false);
    });

    // macOS keeps backgroundThrottling off for the status-item lyric sampler,
    // so the page never sees itself hidden and its animations keep running.
    // Report minimize/hide directly so continuous animations can stop.
    let lastVisible = true;
    const reportVisibility = () => {
      if (!win || win.isDestroyed()) return;
      const visible = win.isVisible() && !win.isMinimized();
      if (visible === lastVisible) return;
      lastVisible = visible;
      sendIpc(win.webContents, 'window-visibility-changed', visible);
    };
    win.on('minimize', reportVisibility);
    win.on('restore', reportVisibility);
    win.on('hide', reportVisibility);
    win.on('show', reportVisibility);
  }

  return {
    prepareForUpdate: () => requestRendererFlush(false),
    cancelUpdatePreparation: () => { closeAllowed = false; },
  };
}

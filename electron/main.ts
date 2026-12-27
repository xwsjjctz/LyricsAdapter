import { app, BrowserWindow, dialog } from 'electron';
import { logger } from './logger';
import { transitionToWindows } from './services/windowsTransition';
import { TransitionProgress } from './services/transitionProgress';
import {
  createWindow,
  setupAppLifecycle,
  getWindow,
  resolveWindowsAppUserModelId,
} from './windowManager';
import { registerCoverProtocol } from './protocols/coverProtocol';
import { registerAudioProtocol } from './protocols/audioProtocol';
import { registerStreamProtocol } from './protocols/streamProtocol';
import { registerGDriveProtocol } from './protocols/gdriveProtocol';
import { registerAllSchemes, registerAppProtocolHandler } from './protocols/appProtocol';
import { gdriveAuth } from './services/gdriveAuth';
import { registerFileHandlers } from './ipc/fileHandlers';
import { registerCoverHandlers } from './ipc/coverHandlers';
import { registerWindowControls } from './ipc/windowHandlers';
import { registerMusicPluginHandlers } from './ipc/musicPluginHandlers';
import { registerDownloadHandlers } from './ipc/downloadHandlers';
import { registerMetadataHandlers } from './ipc/metadataHandlers';
import { registerLyricsHandlers } from './ipc/lyricsHandlers';
import { registerNotificationHandlers } from './ipc/notificationHandlers';
import { registerTypedIpcHandlers } from './ipc/typedHandlers';
import { registerCleanupHandlers } from './ipc/cleanupHandlers';
import { registerSettingsHandlers } from './ipc/settingsHandlers';
import { registerUserDataHandlers } from './ipc/userDataHandlers';
import { registerPersistenceHandlers } from './ipc/persistenceHandlers';
import { registerSystemLyricsHandlers } from './ipc/systemLyricsHandlers';
import { registerFocusGlassHandlers } from './ipc/focusGlassHandlers';
import { registerPlayerControlbarHandlers } from './ipc/playerControlbarHandlers';
import { registerNativePaletteHandlers } from './ipc/nativePaletteHandlers';
import { registerPlaylistSwitcherHandlers } from './ipc/playlistSwitcherHandlers';
import { registerNativeSettingsHandlers } from './ipc/nativeSettingsHandlers';
import { settingsStore } from './services/persistence/settingsStore';
import { filterRendererVisibleSettings, isMainProcessOnlySettingKey } from '../src/shared/persistencePolicy';
import { registerContextMenuHandlers } from './ipc/contextMenuHandlers';
import { initUpdater, scheduleStartupCheck, registerVersionIpc } from './updater';
import { userStateRepository } from './services/persistence/userStateRepository';
import { SystemLyricsCoordinator } from './services/system-lyrics/systemLyricsCoordinator';
import { configureDevelopmentProfile } from './developmentProfile';
import { repairWindowsShellIdentity } from './services/windowsShellIdentity';
import { registerApplicationMenu } from './applicationMenu';
import { sendIpc } from './ipc/ipcMainTyped';

const WINDOWS_SHELL_IDENTITY_SETTLE_MS = 1_000;

// Electron's single-instance lock and Chromium ProcessSingleton both live in
// userData. Isolate the development profile before either lock is acquired so
// an installed build can remain open while Vite launches Electron.
configureDevelopmentProfile(app);

app.commandLine.appendSwitch('disable-gpu-sandbox');
app.commandLine.appendSwitch('disable-features', 'OutOfBlinkCors');
app.commandLine.appendSwitch('log-level', '3');

// Windows taskbar grouping and toast delivery are keyed by the AppUserModelID.
// Keep production identical to electron-builder's appId, but isolate development
// so electron.exe can never replace the installed app's icon in the shell cache.
if (process.platform === 'win32') {
  app.setAppUserModelId(resolveWindowsAppUserModelId(app.isPackaged));
}

// Force the custom schemes to be treated as secure contexts at the Chromium
// level. `registerSchemesAsPrivileged({ secure: true })` does not always
// propagate to the renderer's `--secure-schemes` switch in packaged builds
// (observed on Electron 42: only schemes that also carry `stream: true`
// survive into `--secure-schemes`). Without a secure context, Chromium
// silently ignores `backdrop-filter`, causing frosted-glass surfaces to render
// flat in the packaged app even though they work in dev
// (localhost is a "potentially trustworthy" secure context).
//
// Appending this switch explicitly is belt-and-braces: it guarantees the
// renderer sees `app,cover,audio,stream` in its secure-schemes list
// regardless of how Electron relays the privileged-scheme registration.
app.commandLine.appendSwitch('secure-schemes', 'app,cover,audio,stream,gdrive');

// Register all custom schemes in one call (Electron only honours the first call).
registerAllSchemes();

const hasSingleInstanceLock = app.requestSingleInstanceLock();
if (!hasSingleInstanceLock) {
  logger.warn(
    '[Main] Another instance already owns this profile; exiting this launch.',
  );
  app.quit();
}

const systemLyricsCoordinator = new SystemLyricsCoordinator(action => {
  const window = getWindow();
  if (!window || window.isDestroyed()) return;
  sendIpc(window.webContents, 'system-lyrics-action', action);
});

app.whenReady().then(async () => {
  if (!hasSingleInstanceLock) return;
  const progress = new TransitionProgress();
  if (await transitionToWindows(settingsStore.getDirectoryPath(), () => userStateRepository.initialize(),
    phase => progress.show(phase))) {
    progress.dispose();
    app.quit();
    return;
  }
  // Keep a hidden window until the fallback player exists. Closing the last
  // window earlier would trigger the normal window-all-closed quit handler.
  progress.hide();
  if (process.platform === 'win32' && app.isPackaged) {
    try {
      const shellIdentityRepair = repairWindowsShellIdentity();
      if (
        shellIdentityRepair.appShortcutUpdated
        || shellIdentityRepair.staleDevelopmentShortcutRemoved
      ) {
        logger.info('[WindowsIdentity] Start Menu shortcut identity is current.', {
          removedStaleDevelopmentShortcut:
            shellIdentityRepair.staleDevelopmentShortcutRemoved,
        });
        // Explorer updates AppUserModelID-to-icon associations asynchronously.
        // Let its Start Menu watcher observe the repair before the first HWND is
        // created; otherwise the first launch can retain electron.exe's icon.
        await new Promise<void>(resolve => {
          setTimeout(resolve, WINDOWS_SHELL_IDENTITY_SETTLE_MS);
        });
      }
    } catch (error) {
      logger.warn('[WindowsIdentity] Failed to repair Start Menu identity:', error);
    }
  }
  // User-owned settings/library membership live outside Chromium's replaceable
  // userData directory. Legacy JSON is imported transactionally on first run.
  userStateRepository.initialize();
  // Register the macOS status item eagerly so the music-note icon is visible
  // even before the first renderer update. A system lyrics failure must never
  // prevent the player itself from starting.
  try {
    systemLyricsCoordinator.initialize();
  } catch (error) {
    logger.warn('[SystemLyrics] Failed to initialize the system surface:', error);
  }
  // Register protocol handlers (must be after app is ready)
  await registerAppProtocolHandler();
  registerCoverProtocol();
  registerAudioProtocol();
  registerMusicPluginHandlers();
  registerStreamProtocol();
  registerGDriveProtocol();

  // Register ALL IPC handlers BEFORE creating the window,
  // so the renderer can call settings:getAll and other IPC
  // channels immediately on page load (appStorage.init() runs
  // at module import time in index.tsx).
  registerTypedIpcHandlers();
  registerFileHandlers();
  registerCoverHandlers();
  registerDownloadHandlers();
  registerMetadataHandlers();
  registerLyricsHandlers();
  registerCleanupHandlers();
  registerSettingsHandlers((keys, senderId) => {
    if (!keys || keys.some(key => key === 'app-language' || key === 'app-shortcuts')) registerApplicationMenu(getWindow);
    const visibleKeys = keys ? keys.filter(key => !isMainProcessOnlySettingKey(key)) : null;
    if (visibleKeys && visibleKeys.length === 0) return;
    const entries = visibleKeys
      ? Object.fromEntries(visibleKeys.map(key => [key, settingsStore.get(key) ?? null]))
      : filterRendererVisibleSettings(settingsStore.getAll());
    for (const window of BrowserWindow.getAllWindows()) {
      if (window.webContents.id !== senderId) sendIpc(window.webContents, 'settings-changed', entries, visibleKeys === null);
    }
  });
  registerUserDataHandlers();
  // Store initialization and legacy migrations above must finish before the
  // aggregate read facade can be called by the renderer.
  registerPersistenceHandlers();
  registerNotificationHandlers();
  registerSystemLyricsHandlers(systemLyricsCoordinator);
  registerFocusGlassHandlers();
  registerPlayerControlbarHandlers();
  registerNativePaletteHandlers();
  registerPlaylistSwitcherHandlers();
  registerNativeSettingsHandlers();
  registerContextMenuHandlers();

  await createWindow();
  progress.dispose();
  registerApplicationMenu(getWindow);

  const win = getWindow();
  const windowControls = registerWindowControls(win);  // needs window object

  initUpdater(windowControls.prepareForUpdate, windowControls.cancelUpdatePreparation);
  registerVersionIpc();
  scheduleStartupCheck(5000);

  logger.info('[Main] All IPC handlers registered');
}).catch((error: unknown) => {
  // Never continue with an empty or half-migrated authority store. Legacy JSON
  // remains untouched, so the next launch can retry after the underlying
  // filesystem or safeStorage problem is resolved.
  const message = error instanceof Error ? error.message : String(error);
  logger.error('[Main] Failed to initialize user state:', error);
  dialog.showErrorBox(
    'LyricsAdapter could not start',
    `The user-state database could not be initialized. No legacy data was deleted.\n\n${message}`,
  );
  app.quit();
});

app.on('second-instance', () => {
  const window = getWindow();
  if (!window) return;
  if (window.isMinimized()) window.restore();
  window.show();
  window.focus();
});

app.once('will-quit', () => {
  gdriveAuth.cancelPendingAuth();
  systemLyricsCoordinator.stop();
  userStateRepository.close();
});

setupAppLifecycle();

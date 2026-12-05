// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  settings: new Map<string, string>(),
  /** False mimics safeStorage being unavailable in an unsigned local build. */
  persisted: true,
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

vi.mock('electron', () => ({ shell: { openExternal: vi.fn() } }));
vi.mock('../../../electron/logger', () => ({ logger: mocks.logger }));
// The store keeps session values even when it could not persist them, which is
// what the settings panel relies on for folder selection.
vi.mock('../../../electron/services/persistence/settingsStore', () => ({
  settingsStore: {
    get: (key: string) => mocks.settings.get(key),
    set: (key: string, value: string) => { mocks.settings.set(key, value); return mocks.persisted; },
    delete: (key: string) => { mocks.settings.delete(key); return mocks.persisted; },
  },
}));

import { GDriveAuthService } from '../../../electron/services/gdriveAuth';
import { GDRIVE_CONFIG_SETTING_KEY, GDRIVE_OAUTH_TOKENS_SETTING_KEY } from '../../../src/shared/gdrive';

function signedInAuth(): GDriveAuthService {
  const auth = new GDriveAuthService();
  auth.saveConfig({ clientId: 'client.apps.googleusercontent.com', clientSecret: 'secret' });
  mocks.settings.set(GDRIVE_OAUTH_TOKENS_SETTING_KEY, JSON.stringify({
    accessToken: 'access', refreshToken: 'refresh', expiresAt: Date.now() + 3_600_000, scope: 'drive.readonly', accountEmail: 'owner@example.com',
  }));
  return auth;
}

beforeEach(() => {
  mocks.settings.clear();
  mocks.persisted = true;
  vi.clearAllMocks();
});

describe('Google Drive folder selection in the main process', () => {
  it('saves a folder without touching the OAuth client or the signed-in account', () => {
    const auth = signedInAuth();

    const status = auth.saveConfig({ folderId: 'folder-1', folderName: 'LyricsAdapterPOC' });

    expect(status).toMatchObject({
      configured: true,
      hasClientSecret: true,
      authorized: true,
      accountEmail: 'owner@example.com',
      clientId: 'client.apps.googleusercontent.com',
      folderId: 'folder-1',
      folderName: 'LyricsAdapterPOC',
    });
    // A sync reads the folder back from the store, not from the renderer.
    expect(auth.getSelectedFolderId()).toBe('folder-1');
  });

  it('keeps the folder usable when the build cannot persist secrets', () => {
    // An unsigned local build has no safeStorage: writes are session-only, but
    // selecting a folder must still work and be visible to the next status read.
    mocks.persisted = false;
    const auth = signedInAuth();

    const status = auth.saveConfig({ folderId: 'folder-1', folderName: 'LyricsAdapterPOC' });

    expect(status).toMatchObject({ authorized: true, folderId: 'folder-1', folderName: 'LyricsAdapterPOC' });
    expect(auth.getStatus().folderId).toBe('folder-1');
    expect(mocks.logger.warn).toHaveBeenCalledWith(expect.stringContaining('session memory'));
  });

  it('clears the folder when the panel deselects it', () => {
    const auth = signedInAuth();
    auth.saveConfig({ folderId: 'folder-1', folderName: 'LyricsAdapterPOC' });

    const status = auth.saveConfig({ folderId: null, folderName: null });

    expect(status).toMatchObject({ folderId: null, folderName: null, authorized: true });
    expect(auth.getSelectedFolderId()).toBeNull();
    expect(JSON.parse(mocks.settings.get(GDRIVE_CONFIG_SETTING_KEY)!)).toMatchObject({ clientId: 'client.apps.googleusercontent.com' });
  });

  it('drops the account when the OAuth client changes', () => {
    const auth = signedInAuth();
    auth.saveConfig({ folderId: 'folder-1', folderName: 'LyricsAdapterPOC' });

    const status = auth.saveConfig({ clientId: 'other.apps.googleusercontent.com' });

    expect(status).toMatchObject({ authorized: false, accountEmail: null, folderId: 'folder-1' });
  });
});

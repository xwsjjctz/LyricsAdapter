import { act, renderHook, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { GDriveFolderItem, GDriveSaveConfigPayload, GDriveStatus } from '@/shared/gdrive';
import type { GDriveSyncState } from '@/services/gdrive/gdriveSyncService';

// The panel's own copy stays under test here: translations are asserted as keys,
// so a missing locale entry cannot hide behind the Chinese fallback.
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) => (options ? `${key} ${JSON.stringify(options)}` : key),
    i18n: { language: 'zh' },
  }),
}));

const mocks = vi.hoisted(() => {
  const listeners = new Set<(state: GDriveSyncState) => void>();
  const sync = {
    state: {
      status: 'idle', message: '', errorCode: null, loaded: 0, total: 0, summary: null, lastSyncAt: null,
    } as GDriveSyncState,
    publish(patch: Partial<GDriveSyncState>) {
      sync.state = { ...sync.state, ...patch };
      for (const listener of listeners) listener(sync.state);
    },
    getState: () => sync.state,
    subscribe: (listener: (state: GDriveSyncState) => void) => {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    getStatus: vi.fn<() => Promise<GDriveStatus | null>>(async () => null),
    syncNow: vi.fn(async () => sync.state),
    cancelSync: vi.fn(),
    clearError: vi.fn(),
    clearCache: vi.fn(async () => undefined),
  };
  const api = {
    gdriveGetStatus: vi.fn<() => Promise<GDriveStatus>>(async () => {
      throw new Error('gdriveGetStatus was not stubbed');
    }),
    gdriveListFolders: vi.fn<(parentId?: string) => Promise<GDriveFolderItem[]>>(async () => []),
    gdriveSaveConfig: vi.fn<(payload: GDriveSaveConfigPayload) => Promise<GDriveStatus>>(async () => {
      throw new Error('gdriveSaveConfig was not stubbed');
    }),
  };
  return { listeners, sync, api };
});

vi.mock('@/services/desktopAdapter', () => ({ getDesktopAPI: () => mocks.api }));
vi.mock('@/services/gdrive/gdriveSyncService', () => ({ gdriveSyncService: mocks.sync }));

import { useGDriveSettings } from '@/components/settings/hooks/useGDriveSettings';

const ROOT = { id: 'root', name: 'My Drive' };
const FOLDER = { id: 'folder-1', name: 'LyricsAdapterPOC' };

function status(patch: Partial<GDriveStatus> = {}): GDriveStatus {
  return {
    configured: true,
    hasClientSecret: true,
    authorized: true,
    accountEmail: 'owner@example.com',
    clientId: 'client.apps.googleusercontent.com',
    folderId: null,
    folderName: null,
    ...patch,
  };
}

/** A desktop bridge whose stored config is `stored` and whose Drive root lists FOLDER. */
function bridge(overrides: { stored?: GDriveStatus; save?: (payload: GDriveSaveConfigPayload) => GDriveStatus } = {}) {
  let stored = overrides.stored ?? status();
  mocks.api.gdriveGetStatus.mockImplementation(async () => stored);
  mocks.api.gdriveListFolders.mockImplementation(async () => [FOLDER]);
  mocks.api.gdriveSaveConfig.mockImplementation(async payload => {
    stored = overrides.save
      ? overrides.save(payload)
      : status({ folderId: payload.folderId ?? null, folderName: payload.folderName ?? null });
    return stored;
  });
  return { saved: () => mocks.api.gdriveSaveConfig };
}

async function open() {
  const rendered = renderHook(() => useGDriveSettings());
  await waitFor(() => expect(rendered.result.current.status).not.toBeNull());
  return rendered;
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.sync.state = { status: 'idle', message: '', errorCode: null, loaded: 0, total: 0, summary: null, lastSyncAt: null };
  mocks.sync.syncNow.mockImplementation(async () => mocks.sync.state);
  // The hook reads the initial status through the service, which asks the bridge.
  mocks.sync.getStatus.mockImplementation(async () => mocks.api.gdriveGetStatus());
  mocks.sync.cancelSync.mockClear();
  mocks.sync.clearError.mockClear();
  mocks.sync.clearCache.mockClear();
});

describe('useGDriveSettings sync gate', () => {
  it('refuses to start a sync before a music folder is selected', async () => {
    bridge();
    const { result } = await open();
    expect(result.current.folderId).toBeNull();

    await act(async () => { await result.current.syncNow(); });

    // The button is disabled for this; a programmatic trigger gets guidance
    // instead of a run that can only fail with "no music folder".
    expect(mocks.sync.syncNow).not.toHaveBeenCalled();
    expect(result.current.message).toEqual({ text: 'settingsDialog.gdriveSelectFolderFirst', tone: 'error' });
  });

  it('starts the sync once a folder is selected', async () => {
    bridge({ stored: status({ folderId: FOLDER.id, folderName: FOLDER.name }) });
    const { result } = await open();
    expect(result.current.folderId).toBe(FOLDER.id);

    await act(async () => { await result.current.syncNow(); });

    expect(mocks.sync.syncNow).toHaveBeenCalledTimes(1);
  });
});

describe('useGDriveSettings sync failures', () => {
  it('shows a failed sync once, in the user\'s language', async () => {
    bridge({ stored: status({ folderId: FOLDER.id, folderName: FOLDER.name }) });
    mocks.sync.syncNow.mockImplementation(async () => {
      mocks.sync.publish({ status: 'error', message: 'No Google Drive music folder is selected', errorCode: 'no-folder' });
      return mocks.sync.state;
    });

    const { result } = await open();
    await act(async () => { await result.current.syncNow(); });

    expect(result.current.syncError).toBe('settingsDialog.gdriveErrorNoFolder');
    // `message` stays empty: a copy here is what showed the error twice.
    expect(result.current.message).toBeNull();
  });

  it('clears the failure when a new run starts', async () => {
    bridge({ stored: status({ folderId: FOLDER.id, folderName: FOLDER.name }) });
    mocks.sync.syncNow.mockImplementation(async () => {
      mocks.sync.publish({ status: 'error', message: 'Drive is offline', errorCode: 'sync-failed' });
      return mocks.sync.state;
    });

    const { result } = await open();
    await act(async () => { await result.current.syncNow(); });
    expect(result.current.syncError).toBe('settingsDialog.gdriveSyncFailedDetail {"error":"Drive is offline"}');

    act(() => { mocks.sync.publish({ status: 'syncing', message: '', errorCode: null }); });
    expect(result.current.syncError).toBe('');
  });
});

describe('useGDriveSettings folder selection', () => {
  it('browses into a folder, saves it and starts the first sync', async () => {
    const { saved } = bridge();
    const { result } = await open();
    await waitFor(() => expect(result.current.folders).toEqual([FOLDER]));
    expect(result.current.currentFolderId).toBe(ROOT.id);

    await act(async () => { await result.current.enterFolder(FOLDER); });

    // Browsing into a folder is not choosing it.
    expect(result.current.currentFolderId).toBe(FOLDER.id);
    expect(result.current.currentFolderSelected).toBe(false);
    expect(result.current.folderId).toBeNull();

    await act(async () => { await result.current.selectCurrentFolder(); });

    expect(saved()).toHaveBeenCalledWith({ folderId: FOLDER.id, folderName: FOLDER.name });
    expect(result.current.folderId).toBe(FOLDER.id);
    expect(result.current.folderName).toBe(FOLDER.name);
    expect(result.current.currentFolderSelected).toBe(true);
    expect(result.current.message).toEqual({ text: 'settingsDialog.gdriveFolderSelected', tone: 'success' });
    expect(mocks.sync.syncNow).toHaveBeenCalledTimes(1);
    // The save settles first, so the sync reads the folder the panel just stored.
    expect(saved().mock.invocationCallOrder[0]!).toBeLessThan(mocks.sync.syncNow.mock.invocationCallOrder[0]!);
  });

  it('reports a folder the main process did not store instead of claiming success', async () => {
    // e.g. a config write that never reached the store: the panel must say so
    // rather than leaving "no music folder selected" under a success line.
    bridge({ save: () => status() });
    const { result } = await open();
    await act(async () => { await result.current.enterFolder(FOLDER); });

    await act(async () => { await result.current.selectCurrentFolder(); });

    expect(result.current.folderId).toBeNull();
    expect(result.current.message).toEqual({ text: 'settingsDialog.gdriveFolderSaveFailed', tone: 'error' });
    expect(mocks.sync.syncNow).not.toHaveBeenCalled();
  });
});

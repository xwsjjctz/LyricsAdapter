import { act, cleanup, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import SettingsSurface from '@/components/settings/SettingsSurface';
import { settingsManager } from '@/services/storage/settingsManager';
import { cloudSourceHealth } from '@/services/cloud/cloudSourceHealth';
import i18n from '@/services/i18n';
import { shortcutManager } from '@/services/shortcuts';
import { musicPluginStore } from '@/stores/musicPluginStore';
import type { NativeSettingsAction, NativeSettingsControl, NativeSettingsState } from '@/types/nativeSettings';

const mocks = vi.hoisted(() => {
  const api = { start: vi.fn(), update: vi.fn(), stop: vi.fn(), onAction: vi.fn() };
  // One stable bridge object, like the real desktop adapter.
  const desktop = { platform: 'darwin', osRelease: '25.1.0', ipc: { nativeSettings: api, confirm: undefined as ReturnType<typeof vi.fn> | undefined }, coverCacheInfo: vi.fn(), clearCoverCache: vi.fn() };
  return { api, desktop, unsubscribe: vi.fn() };
});
vi.mock('@/services/desktopAdapter', async importOriginal => ({
  ...await importOriginal<typeof import('@/services/desktopAdapter')>(),
  getDesktopAPI: () => mocks.desktop,
}));

const lastState = () => mocks.api.update.mock.calls.at(-1)![0] as NativeSettingsState;
const findControl = (state: NativeSettingsState, id: string) => state.sections
  .flatMap(section => section.blocks).flatMap(block => [...block.headingControls, ...block.rows.flatMap(row => row.controls)])
  .find(item => 'id' in item && item.id === id) as Extract<NativeSettingsControl, { id: string }> | undefined;
const emit = (action: Partial<NativeSettingsAction> & Pick<NativeSettingsAction, 'type'>) =>
  act(() => (mocks.api.onAction.mock.calls[0]![0] as (a: NativeSettingsAction) => void)({ id: '', value: 0, text: '', code: '', ...action }));

async function open(onClose = vi.fn()) {
  const view = render(<SettingsSurface initialSection="general" onClose={onClose} onPreviewWelcome={vi.fn()} />);
  await waitFor(() => expect(mocks.api.update).toHaveBeenCalled());
  return { view, onClose };
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.desktop.ipc.confirm = undefined;
  mocks.desktop.platform = 'darwin';
  mocks.desktop.osRelease = '25.1.0';
  mocks.api.start.mockResolvedValue({ ok: true, data: true });
  mocks.api.update.mockResolvedValue({ ok: true });
  mocks.api.stop.mockResolvedValue({ ok: true });
  mocks.api.onAction.mockReturnValue(mocks.unsubscribe);
  mocks.desktop.coverCacheInfo.mockResolvedValue({ entries: 0, bytes: 0 });
  mocks.desktop.clearCoverCache.mockResolvedValue({ entries: 0, bytes: 0 });
  musicPluginStore.setState({ plugins: [], loaded: true, error: '' });
  shortcutManager.resetAllToDefaults();
});
afterEach(() => { cleanup(); shortcutManager.resetAllToDefaults(); vi.restoreAllMocks(); });

describe('settings on macOS 26 native glass', () => {
  it('leaves only the dimming backdrop in the page and hands every section to AppKit', async () => {
    const { view } = await open();
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(view.container.querySelector('.settings-sheet-backdrop')).toHaveAttribute('data-native-settings', 'true');
    const state = lastState();
    expect(state).toMatchObject({ open: true, reveal: { section: 'general', token: 0 }, dialog: null });
    expect(state.sections.map(section => section.id)).toEqual(['general', 'plugins', 'cloud', 'focus', 'shortcuts']);
    expect(findControl(state, 'general:language')).toMatchObject({ type: 'popup' });
  });

  it('closes from AppKit and stops the sheet when unmounted', async () => {
    const { view, onClose } = await open();
    emit({ type: 'close' });
    expect(onClose).toHaveBeenCalledTimes(1);
    view.unmount();
    expect(mocks.api.stop).toHaveBeenCalled();
    expect(mocks.unsubscribe).toHaveBeenCalled();
  });

  it('keeps the 123Pan draft in React and marks its section unsaved', async () => {
    await open();
    emit({ type: 'field', id: 'cloud:url', text: 'https://dav.example' });
    await waitFor(() => expect(findControl(lastState(), 'cloud:url')).toMatchObject({ value: 'https://dav.example' }));
    expect(lastState().sections.find(section => section.id === 'cloud')!.unsaved).toBe(true);
  });

  it('switches the cloud tab to Google Drive and reports its input back to React', async () => {
    // A ready Drive account, as the main process reports it (never a token or the secret).
    const status = {
      configured: true, hasClientSecret: true, authorized: true, accountEmail: 'me@example.com',
      clientId: 'abc.apps.googleusercontent.com', folderId: 'root', folderName: 'My Drive',
    };
    const gdrive = {
      gdriveGetStatus: vi.fn().mockResolvedValue(status),
      gdriveListFolders: vi.fn().mockResolvedValue([{ id: 'folder-1', name: 'Music' }]),
      gdriveSaveConfig: vi.fn().mockResolvedValue(status),
    };
    Object.assign(mocks.desktop, gdrive);
    try {
      await open();
      // Only Drive is set up, so the tab opens on its panel; without a confirmed
      // connection the switcher shows no check yet.
      await waitFor(() => expect(findControl(lastState(), 'cloud:source')).toMatchObject({ value: 'gdrive' }));
      const driveOption = () => (findControl(lastState(), 'cloud:source') as { options: { value: string; symbol?: string }[] }).options
        .find(option => option.value === 'gdrive')!;
      expect(driveOption()).toEqual({ value: 'gdrive', title: i18n.t('settingsDialog.gdriveTitle'), icon: 'source-gdrive.png' });
      // A confirmed connection earns the green check, as on Android.
      act(() => cloudSourceHealth.markConnected('gdrive'));
      await waitFor(() => expect(driveOption()).toEqual({
        value: 'gdrive', title: i18n.t('settingsDialog.gdriveTitle'), icon: 'source-gdrive.png', symbol: 'checkmark.circle.fill', tone: 'success',
      }));
      await waitFor(() => expect(findControl(lastState(), 'cloud:drive:folder:folder-1')).toBeDefined());
      expect(findControl(lastState(), 'cloud:url')).toBeUndefined();

      emit({ type: 'field', id: 'cloud:drive:client-id', text: 'another.apps.googleusercontent.com' });
      await waitFor(() => expect(findControl(lastState(), 'cloud:drive:client-id'))
        .toMatchObject({ value: 'another.apps.googleusercontent.com' }));

      emit({ type: 'popup', id: 'cloud:source', text: 'webdav' });
      await waitFor(() => expect(findControl(lastState(), 'cloud:url')).toBeDefined());
      expect(findControl(lastState(), 'cloud:drive:client-id')).toBeUndefined();
    } finally {
      cloudSourceHealth.markCacheCleared('gdrive');
      for (const key of Object.keys(gdrive)) delete (mocks.desktop as unknown as Record<string, unknown>)[key];
    }
  });

  it('applies Focus Mode sliders as they move', async () => {
    const setFontSize = vi.spyOn(settingsManager, 'setFocusLyricsFontSize').mockResolvedValue(undefined as never);
    await open();
    emit({ type: 'slider', id: 'focus:font-size', value: 32 });
    expect(setFontSize).toHaveBeenCalledWith(32);
  });

  it('records a shortcut from keys AppKit forwards', async () => {
    await open();
    emit({ type: 'record', id: 'shortcut:toggleFocusMode' });
    await waitFor(() => expect(findControl(lastState(), 'shortcut:toggleFocusMode')).toMatchObject({ recording: true }));
    emit({ type: 'record-key', id: 'shortcut:toggleFocusMode', text: 'L', code: 'KeyL', value: 1 | 8 });
    expect(shortcutManager.getShortcut('toggleFocusMode').currentKey).toBe('CmdOrCtrl+Shift+L');
    await waitFor(() => expect(findControl(lastState(), 'shortcut:toggleFocusMode')).toMatchObject({ recording: false, state: 'custom' }));
  });

  it('shows the cover cache size and clears it from AppKit', async () => {
    mocks.desktop.coverCacheInfo.mockResolvedValue({ entries: 3, bytes: 2048 });
    await open();
    const coverRow = () => lastState().sections.flatMap(section => section.blocks).flatMap(block => block.rows)
      .find(entry => entry.id === 'general:cover-cache')!;
    await waitFor(() => expect(coverRow().controls[0]).toMatchObject({ type: 'label', text: '2.0 KiB' }));
    expect(findControl(lastState(), 'general:clear-cover-cache')).toMatchObject({ enabled: true });
    emit({ type: 'button', id: 'general:clear-cover-cache' });
    expect(mocks.desktop.clearCoverCache).toHaveBeenCalledTimes(1);
    await waitFor(() => expect(coverRow().controls[0]).toMatchObject({ text: '0 B' }));
    // Nothing left to clear.
    expect(findControl(lastState(), 'general:clear-cover-cache')).toMatchObject({ enabled: false });
  });

  it('reports a failed cover cache clear in the row', async () => {
    mocks.desktop.coverCacheInfo.mockResolvedValue({ entries: 1, bytes: 10 });
    mocks.desktop.clearCoverCache.mockRejectedValue(new Error('EACCES'));
    await open();
    await waitFor(() => expect(findControl(lastState(), 'general:clear-cover-cache')).toMatchObject({ enabled: true }));
    emit({ type: 'button', id: 'general:clear-cover-cache' });
    const coverRow = () => lastState().sections.flatMap(section => section.blocks).flatMap(block => block.rows)
      .find(entry => entry.id === 'general:cover-cache')!;
    // The row's description gives way to the failure, in the error tone.
    const description = coverRow().detail;
    await waitFor(() => expect(coverRow().detailTone).toBe('error'));
    expect(coverRow().detail).not.toBe(description);
    expect(findControl(lastState(), 'general:clear-cover-cache')).toMatchObject({ enabled: true });
  });

  it('uses the system confirmation instead of stacking an AppKit card on top', async () => {
    const confirm = vi.fn().mockResolvedValue({ ok: true, data: true });
    const reset = vi.spyOn(shortcutManager, 'resetAllToDefaults');
    mocks.desktop.ipc.confirm = confirm;
    await open();
    emit({ type: 'button', id: 'shortcuts:reset-all' });
    await waitFor(() => expect(reset).toHaveBeenCalledTimes(1));
    expect(confirm).toHaveBeenCalledWith(expect.objectContaining({
      title: i18n.t('settings.shortcuts.resetAllConfirm'), destructive: false,
    }));
    expect(mocks.api.update.mock.calls.every(([state]) => state.dialog === null)).toBe(true);
  });

  it('asks before resetting every shortcut', async () => {
    await open();
    emit({ type: 'button', id: 'shortcuts:reset-all' });
    await waitFor(() => expect(lastState().dialog).toMatchObject({ destructive: false, busy: false }));
    emit({ type: 'dialog', text: 'cancel' });
    await waitFor(() => expect(lastState().dialog).toBeNull());
  });

  it('falls back to the web sheet when AppKit cannot take over', async () => {
    mocks.api.start.mockResolvedValue({ ok: true, data: false });
    render(<SettingsSurface initialSection="general" onClose={vi.fn()} onPreviewWelcome={vi.fn()} />);
    expect(await screen.findByRole('dialog')).toBeInTheDocument();
    expect(mocks.api.update).not.toHaveBeenCalled();
  });

  it('keeps older macOS and other platforms on the web sheet', () => {
    mocks.desktop.osRelease = '24.6.0';
    const older = render(<SettingsSurface initialSection="general" onClose={vi.fn()} onPreviewWelcome={vi.fn()} />);
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    older.unmount();
    mocks.desktop.platform = 'win32';
    mocks.desktop.osRelease = '10.0.26100';
    render(<SettingsSurface initialSection="general" onClose={vi.fn()} onPreviewWelcome={vi.fn()} />);
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    expect(mocks.api.start).not.toHaveBeenCalled();
  });
});

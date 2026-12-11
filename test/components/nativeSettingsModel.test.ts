import { describe, expect, it, vi } from 'vitest';
import type { TFunction } from 'i18next';
import {
  cloudBlocks, configurationFieldId, configurationRows, generalBlocks, row, shortcutsBlocks, sourceLoginRows,
  type CloudModel, type GDriveCloudModel,
} from '@/components/settings/native/nativeSettingsModel';
import type { SourceLogin } from '@/components/settings/hooks/useSourceLogin';
import type { ConfigurationField } from '@/shared/plugin';
import type { ShortcutAction, ShortcutConfig } from '@/services/shortcuts';
import { NATIVE_SETTINGS_LIMITS, type NativeSettingsControl, type NativeSettingsRow } from '@/types/nativeSettings';

// Keys stand in for translations; interpolation values are kept so tests can see them.
const t = ((key: string, options?: Record<string, unknown>) => (options ? `${key} ${JSON.stringify(options)}` : key)) as unknown as TFunction;
const control = (rows: NativeSettingsRow[], id: string) => rows.flatMap(entry => entry.controls)
  .find(item => 'id' in item && item.id === id) as Extract<NativeSettingsControl, { id: string }> | undefined;

describe('native settings snapshot', () => {
  it('keeps rows within the limits the main process accepts', () => {
    const long = 'x'.repeat(NATIVE_SETTINGS_LIMITS.text + 10);
    const built = row('r', 'inline', {
      title: long, controls: Array.from({ length: NATIVE_SETTINGS_LIMITS.controls + 2 }, () => ({ type: 'spinner' as const })),
    });
    expect(built.title).toHaveLength(NATIVE_SETTINGS_LIMITS.text);
    expect(built.controls).toHaveLength(NATIVE_SETTINGS_LIMITS.controls);
    expect(built).toMatchObject({ detail: '', footnote: '', tone: 'default', detailTone: 'secondary' });
  });

  it('offers the installed-app update only when the build supports updates', () => {
    const general = (updater: Partial<{ visible: boolean; downloaded: boolean; busy: boolean }>) => generalBlocks({
      language: 'zh', languages: [{ value: 'zh', title: '中文' }], downloadPath: '/music', downloadRevision: 2, appVersion: '1.0.0',
      coverCache: { visible: false, size: '', empty: true, busy: false, error: '' },
      updater: { visible: false, status: 'updater.checking', error: '', downloaded: false, busy: false, ...updater },
    }, t)[0]!.rows;
    expect(general({}).map(entry => entry.id)).toEqual(['general:language', 'general:download', 'general:about']);
    expect(control(general({}), 'general:download-path')).toMatchObject({ type: 'field', value: '/music', revision: 2 });
    expect(control(general({ visible: true, busy: true }), 'general:check')).toMatchObject({ enabled: false });
    expect(control(general({ visible: true, downloaded: true }), 'general:restart')).toMatchObject({ style: 'primary' });
  });

  it('shows the cover cache with its size, and clears only a non-empty cache', () => {
    const general = (coverCache: Partial<{ visible: boolean; size: string; empty: boolean; busy: boolean; error: string }>) => generalBlocks({
      language: 'zh', languages: [{ value: 'zh', title: '中文' }], downloadPath: '', downloadRevision: 0, appVersion: '1.0.0',
      coverCache: { visible: true, size: '12.0 MiB', empty: false, busy: false, error: '', ...coverCache },
      updater: { visible: false, status: '', error: '', downloaded: false, busy: false },
    }, t)[0]!.rows;
    expect(general({}).map(entry => entry.id)).toEqual(['general:language', 'general:download', 'general:cover-cache', 'general:about']);
    expect(general({}).find(entry => entry.id === 'general:cover-cache')).toMatchObject({
      title: 'settings.coverCache', detail: '', detailTone: 'secondary', tone: 'default',
      controls: [{ type: 'label', text: '12.0 MiB' }, { type: 'button', id: 'general:clear-cover-cache', enabled: true }],
    });
    expect(control(general({ empty: true }), 'general:clear-cover-cache')).toMatchObject({ enabled: false });
    expect(control(general({ busy: true }), 'general:clear-cover-cache')).toMatchObject({ enabled: false });
    expect(general({ error: 'failed' }).find(entry => entry.id === 'general:cover-cache')).toMatchObject({ detail: 'failed', detailTone: 'error' });
    expect(general({ visible: false }).map(entry => entry.id)).not.toContain('general:cover-cache');
  });

  it('builds plugin configuration fields under their own id segment', () => {
    const fields: [string, ConfigurationField][] = [
      ['cache', { type: 'string', title: 'Cache dir', default: '' } as ConfigurationField],
      ['key', { type: 'string', format: 'secret', title: 'API key', default: '' } as ConfigurationField],
      ['model', { type: 'string', title: 'Model', default: 'a', enum: ['a', 'b'] } as ConfigurationField],
      ['stream', { type: 'boolean', title: 'Stream', default: false } as ConfigurationField],
    ];
    const prefix = 'plugin:llm:config';
    const rows = configurationRows(prefix, {
      fields, values: { cache: '/tmp' }, drafts: { cache: '/typed' }, secretDrafts: {}, revisions: { [configurationFieldId(prefix, 'key')]: 3 },
      configuredSecrets: [], busy: false, cacheEntries: 0, cacheBytes: 0, error: '',
    }, t);
    // A field named "cache" does not collide with the clear-cache button.
    expect(control(rows, configurationFieldId(prefix, 'cache'))).toMatchObject({ type: 'field', value: '/typed' });
    expect(control(rows, `${prefix}:cache`)).toMatchObject({ type: 'button', enabled: false });
    expect(control(rows, configurationFieldId(prefix, 'key'))).toMatchObject({ type: 'field', secure: true, value: '', revision: 3, placeholder: 'plugins.secretEmpty' });
    expect(control(rows, `${configurationFieldId(prefix, 'key')}:save`)).toMatchObject({ enabled: false });
    expect(control(rows, `${configurationFieldId(prefix, 'key')}:clear`)).toBeUndefined();
    expect(control(rows, configurationFieldId(prefix, 'model'))).toMatchObject({ type: 'popup', value: 'a', options: [{ value: 'a', title: 'a' }, { value: 'b', title: 'b' }] });
    expect(control(rows, configurationFieldId(prefix, 'stream'))).toMatchObject({ type: 'switch', on: false });

    const configured = configurationRows(prefix, {
      fields, values: {}, drafts: {}, secretDrafts: { key: 'sk-new' }, revisions: {},
      configuredSecrets: ['key'], busy: false, cacheEntries: 2, cacheBytes: 2048, error: 'Rejected',
    }, t);
    expect(control(configured, `${configurationFieldId(prefix, 'key')}:save`)).toMatchObject({ enabled: true });
    expect(control(configured, `${configurationFieldId(prefix, 'key')}:clear`)).toMatchObject({ type: 'button' });
    expect(configured.at(-1)).toMatchObject({ layout: 'message', tone: 'error', title: 'Rejected' });
  });

  it('shows the QR code until sign-in and keeps the cookie a saved credential', () => {
    const login = (overrides: Partial<SourceLogin>): SourceLogin => ({
      login: 'qq-qr', qrSupported: true, cookie: '', cookieDirty: false, signedIn: false, qrState: 'waiting',
      qrImage: 'data:image/png;base64,iVBORw0KGgo=', qrMsg: '', qrScanning: true, isSaving: false, message: null,
      setCookie: vi.fn(), saveCookie: vi.fn(), startQr: vi.fn(), logout: vi.fn(), ...overrides,
    });
    const waiting = sourceLoginRows('p', login({}), 0, t);
    expect(waiting.map(entry => entry.id)).toEqual(['p:qr', 'p:qr-image', 'p:cookie', 'p:cookie-save']);
    expect(control(waiting, 'p:cookie-save')).toMatchObject({ enabled: false });
    const signedIn = sourceLoginRows('p', login({ signedIn: true, qrScanning: false, qrImage: null, cookie: 'a=b', cookieDirty: true }), 4, t);
    expect(signedIn.map(entry => entry.id)).not.toContain('p:qr-image');
    expect(control(signedIn, 'p:logout')).toBeDefined();
    expect(control(signedIn, 'p:cookie')).toMatchObject({ value: 'a=b', revision: 4, lines: 3 });
    expect(signedIn.find(entry => entry.id === 'p:cookie-save')!.controls[0]).toMatchObject({ type: 'label', text: 'settingsDialog.unsaved' });
    const loading = sourceLoginRows('p', login({ qrState: 'loading', qrImage: null }), 0, t);
    expect(loading[0]!.controls).toEqual([{ type: 'spinner' }]);
  });

  it('marks customised bindings and offers Replace only for the key being recorded', () => {
    const config = (currentKey: string, defaultKey: string, name: string): ShortcutConfig =>
      ({ id: name, name, description: '', currentKey, defaultKey } as unknown as ShortcutConfig);
    const shortcuts = {
      playPause: config('Space', 'Space', 'shortcut.playPause'),
      toggleFocusMode: config('CmdOrCtrl+L', 'CmdOrCtrl+Enter', 'shortcut.toggleFocusMode'),
    } as Record<ShortcutAction, ShortcutConfig>;
    const blocks = shortcutsBlocks({
      shortcuts, list: Object.entries(shortcuts) as [ShortcutAction, ShortcutConfig][],
      editingAction: 'toggleFocusMode', conflict: { action: 'playPause', key: 'Space' }, displayKey: key => key,
    }, t);
    const rows = blocks[0]!.rows;
    // The card keeps the one action that applies to every binding, and no legend copy.
    expect(control(rows, 'shortcuts:reset-all')).toMatchObject({ type: 'button', title: 'settings.shortcuts.resetAll' });
    expect(control(rows, 'shortcut:playPause')).toMatchObject({ type: 'shortcut', state: 'default', recording: false });
    expect(control(rows, 'shortcut:playPause:reset')).toBeUndefined();
    expect(control(rows, 'shortcut:toggleFocusMode')).toMatchObject({ state: 'custom', recording: true });
    expect(control(rows, 'shortcut:toggleFocusMode:reset')).toMatchObject({ symbol: 'arrow.counterclockwise' });
    expect(control(rows, 'shortcut:toggleFocusMode:replace')).toMatchObject({ style: 'primary' });
    expect(rows.find(entry => entry.id === 'shortcut:toggleFocusMode:conflict')).toMatchObject({ tone: 'accent' });
  });

  it('shows the 123Pan draft as unsaved and its test as running', () => {
    const rows = cloud({}).rows;
    expect(rows[0]).toMatchObject({ id: 'cloud:source', title: 'settingsDialog.cloudSource' });
    expect(control(rows, 'cloud:source')).toMatchObject({ type: 'popup', value: 'webdav', size: 'regular' });
    expect(control(rows, 'cloud:password')).toMatchObject({ secure: true, value: 'secret' });
    expect(rows.find(entry => entry.id === 'cloud:save')!.controls.map(item => item.type)).toEqual(['label', 'spinner', 'button']);
    expect(control(rows, 'cloud:save')).toMatchObject({ title: 'settingsDialog.webdavTesting', enabled: false });
  });

  it('marks each cloud provider with a green check once it is ready', () => {
    const optionsOf = (overrides: Partial<CloudModel>) => (control(cloud(overrides).rows, 'cloud:source') as Extract<NativeSettingsControl, { type: 'popup' }>).options;
    expect(optionsOf({})).toEqual([
      { value: 'webdav', title: 'settingsDialog.webdavTitle', icon: 'source-123pan.png', symbol: 'checkmark.circle.fill', tone: 'success' },
      { value: 'gdrive', title: 'settingsDialog.gdriveTitle', icon: 'source-gdrive.png', symbol: 'checkmark.circle.fill', tone: 'success' },
    ]);
    expect(optionsOf({ webdavReady: false, driveReady: false })).toEqual([
      { value: 'webdav', title: 'settingsDialog.webdavTitle', icon: 'source-123pan.png' },
      { value: 'gdrive', title: 'settingsDialog.gdriveTitle', icon: 'source-gdrive.png' },
    ]);
    // The browser build has no Drive panel, so Drive is not an option at all.
    expect(optionsOf({ driveAvailable: false }).map(option => option.value)).toEqual(['webdav']);
  });

  it('renders the Drive panel only while Drive is the selected source', () => {
    expect(cloud({ source: 'gdrive' }).rows.map(entry => entry.id)).
      not.toContain('cloud:url');
    const rows = cloud({ source: 'gdrive' }).rows;
    expect(control(rows, 'cloud:drive:client-id')).toMatchObject({ type: 'field', value: 'abc.apps.googleusercontent.com' });
    expect(control(rows, 'cloud:drive:client-secret')).toMatchObject({ type: 'field', secure: true, placeholder: 'settingsDialog.gdriveClientSecretStored' });
    expect(control(rows, 'cloud:drive:secret-clear')).toBeUndefined();
    expect(control(rows, 'cloud:drive:save')).toBeUndefined();
    // The account line takes the full width so the e-mail never wraps letter by letter.
    expect(rows.find(entry => entry.id === 'cloud:drive:account')).toMatchObject({
      layout: 'stacked',
      title: 'settingsDialog.gdriveAccountConnected {"account":"me@example.com"}',
    });
    expect(control(rows, 'cloud:drive:authorize')).toMatchObject({ style: 'secondary', title: 'settingsDialog.gdriveReauthorize' });
    expect(control(rows, 'cloud:drive:disconnect')).toMatchObject({ enabled: true });
    expect(control(rows, 'cloud:drive:sync')).toMatchObject({ enabled: true });
    // Each listed folder enters itself; the folder being browsed is a status line.
    expect(control(rows, 'cloud:drive:folder:folder-1')).toMatchObject({ title: 'Holiday' });
    expect(rows.find(entry => entry.id === 'cloud:drive:current-folder')).toMatchObject({
      title: 'settingsDialog.gdriveCurrentFolder {"name":"Music"}',
    });
  });

  it('keeps the folder toolbar to its two icon buttons so the path keeps the row', () => {
    const rows = cloud({ source: 'gdrive', gdrive: drive({ currentFolderId: 'folder-2', breadcrumb: 'My Drive / LyricsAdapterPOC' }) }).rows;
    const toolbar = rows.find(entry => entry.id === 'cloud:drive:folder')!;
    expect(toolbar).toMatchObject({ layout: 'stacked', detail: 'My Drive / LyricsAdapterPOC' });
    expect(toolbar.controls.flatMap(entry => ('id' in entry ? [entry.id] : [])))
      .toEqual(['cloud:drive:folder-up', 'cloud:drive:folder-refresh']);
    // Icon-only buttons are named by `label`, never by a title or a tooltip.
    expect(control(rows, 'cloud:drive:folder-up')).toMatchObject({ title: '', symbol: 'arrow.up', label: 'settingsDialog.gdriveFolderUp' });
    expect(control(rows, 'cloud:drive:folder-refresh')).toMatchObject({ title: '', label: 'settingsDialog.gdriveFolderRefresh' });
    // Choosing the folder is its own step, beside the folder it applies to.
    expect(rows.find(entry => entry.id === 'cloud:drive:current-folder')).toMatchObject({
      detail: 'settingsDialog.gdriveUseFolderHint',
      controls: [{ type: 'button', id: 'cloud:drive:folder-use', enabled: true, title: 'settingsDialog.gdriveUseFolder' }],
    });
  });

  it('stops offering "use this folder" once the browsed folder is the music folder', () => {
    const rows = cloud({ source: 'gdrive', gdrive: drive({ currentFolderId: 'folder-1' }) }).rows;
    expect(control(rows, 'cloud:drive:folder-use')).toMatchObject({ enabled: false });
    expect(rows.find(entry => entry.id === 'cloud:drive:current-folder')).toMatchObject({ detail: '' });
  });

  it('offers no sync until a music folder is selected', () => {
    const rows = cloud({ source: 'gdrive', gdrive: drive({ folderId: null, folderName: null, currentFolderId: 'folder-2' }) }).rows;
    expect(control(rows, 'cloud:drive:sync')).toMatchObject({ enabled: false });
    expect(control(rows, 'cloud:drive:folder-use')).toMatchObject({ enabled: true });
    expect(rows.find(entry => entry.id === 'cloud:drive:sync-needs-folder')).toMatchObject({ layout: 'note' });
  });

  it('labels a folder saved without a name by its id, matching the sync gate', () => {
    const rows = cloud({ source: 'gdrive', gdrive: drive({ folderId: 'folder-1', folderName: null }) }).rows;
    expect(rows.find(entry => entry.id === 'cloud:drive:current-folder')).toMatchObject({
      title: 'settingsDialog.gdriveCurrentFolder {"name":"folder-1"}',
    });
    // The same id keeps the sync button enabled.
    expect(control(rows, 'cloud:drive:sync')).toMatchObject({ enabled: true });
  });

  it('shows one error line per failed action', () => {
    const syncFailure = cloud({ source: 'gdrive', gdrive: drive({ syncError: 'settingsDialog.gdriveErrorNoFolder' }) }).rows;
    expect(syncFailure.filter(entry => entry.layout === 'message').map(entry => entry.id)).toEqual(['cloud:drive:sync-error']);
    // A sync failure never repeats through the shared message line.
    const both = cloud({ source: 'gdrive', gdrive: drive({ syncError: 'settingsDialog.gdriveErrorNoFolder', message: { text: 'saved', tone: 'success' } }) }).rows;
    expect(both.filter(entry => entry.layout === 'message').map(entry => entry.id)).toEqual(['cloud:drive:sync-error', 'cloud:drive:message']);
  });

  it('asks for a sign-in instead of offering folders while Drive is signed out', () => {
    const rows = cloud({ source: 'gdrive', gdrive: drive({ authorized: false, hasStoredSecret: false, folders: [] }) }).rows;
    expect(control(rows, 'cloud:drive:secret-clear')).toBeUndefined();
    expect(control(rows, 'cloud:drive:folder-use')).toMatchObject({ enabled: false });
    expect(control(rows, 'cloud:drive:authorize')).toMatchObject({ style: 'primary', title: 'settingsDialog.gdriveAuthorize' });
    expect(control(rows, 'cloud:drive:sync')).toMatchObject({ enabled: false });
    expect(rows.find(entry => entry.id === 'cloud:drive:folder-signin')).toMatchObject({ layout: 'note' });
  });

  it('shows a failed folder listing beside the browser', () => {
    const rows = cloud({ source: 'gdrive', gdrive: drive({ folders: [], folderError: 'Quota exceeded' }) }).rows;
    expect(rows.find(entry => entry.id === 'cloud:drive:folder-error')).toMatchObject({
      layout: 'message', tone: 'error', title: 'settingsDialog.gdriveFolderError {"error":"Quota exceeded"}',
    });
    expect(rows.find(entry => entry.id === 'cloud:drive:sync-error')).toBeUndefined();
  });
});

/** The renderer-safe Drive state, as the native sheet receives it. */
function drive(overrides: Partial<GDriveCloudModel> = {}): GDriveCloudModel {
  return {
    clientId: 'abc.apps.googleusercontent.com', clientSecret: '', revision: 0, hasStoredSecret: true,
    isDirty: false, isSaving: false, isAuthorizing: false, isBrowsing: false,
    isSyncing: false, authorized: true, accountEmail: 'me@example.com', folderId: 'folder-1', folderName: 'Music',
    currentFolderId: 'folder-1', breadcrumb: 'My Drive / Music', folders: [{ id: 'folder-1', name: 'Holiday' }], folderError: '',
    syncProgress: '', syncError: '', message: null, ...overrides,
  };
}

/** One cloud card, built from a complete model so each test changes only its subject. */
function cloud(overrides: Partial<CloudModel>) {
  const rows = cloudBlocks({
    source: 'webdav', webdavReady: true, driveReady: true, driveAvailable: true,
    serverUrl: 'https://dav', username: 'me', password: 'secret', revision: 0,
    isDirty: true, isTesting: true, isSaving: false, message: null, gdrive: drive(), ...overrides,
  }, t)[0]!;
  return rows;
}

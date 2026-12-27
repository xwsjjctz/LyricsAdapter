// @vitest-environment node
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { afterEach, describe, expect, it, vi } from 'vitest';

const crypto = vi.hoisted(() => ({
  isEncryptionAvailable: vi.fn(() => true),
  getSelectedStorageBackend: vi.fn(() => 'fixture'),
  decryptString: vi.fn((value: Buffer) => value.toString()),
}));
vi.mock('electron', () => ({ safeStorage: crypto }));

import { collectMacAccountsFromSource, collectNativeAccountsFromSource, enablePreviouslyTrusted } from '../../../electron/services/nativeMigration';
import { MusicPluginRegistry } from '../../../electron/services/plugins/musicPluginRegistry';

const temporary: string[] = [];
afterEach(() => {
  for (const folder of temporary.splice(0)) fs.rmSync(folder, { recursive: true, force: true });
  vi.clearAllMocks();
});

const encrypted = (text: string) => 'enc:' + Buffer.from(text).toString('hex');
function fixture(settings: Record<string, string>): string {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'la-native-accounts-'));
  temporary.push(root);
  const db = new DatabaseSync(path.join(root, 'state.sqlite3'));
  try {
    db.exec('PRAGMA user_version=1; CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    const statement = db.prepare('INSERT INTO settings VALUES(?,?)');
    for (const [key, value] of Object.entries(settings)) statement.run(key, value);
  } finally { db.close(); }
  return root;
}

const code = 'throw new Error("this must never execute")';
function plugin(root: string, id: string, legacy = false): string {
  const dir = path.join(root, legacy ? 'music-plugins' : 'plugin', id);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({
    id, name: id, version: '1.2.3', apiVersion: 1, main: 'main.cjs',
    requiresCookie: true, capabilities: ['search', 'stream'],
  }));
  fs.writeFileSync(path.join(dir, 'main.cjs'), code);
  return dir;
}

describe('isolated native account export', () => {
  it('preserves provider scope, account aliases and disabled state without loading plugin code or modifying SQLite', () => {
    const dav = { serverUrl: 'https://example.invalid/dav', username: 'fixture', password: 'fake' };
    const root = fixture({
      'webdav-config': encrypted(JSON.stringify(dav)),
      'gdrive-config': encrypted(JSON.stringify({ clientId: 'fixture.apps.googleusercontent.com' })),
      'gdrive-oauth-tokens': encrypted(JSON.stringify({ refreshToken: 'fake-token', expiresAt: 1900000000123 })),
      qq_music_cookie: encrypted('qq-fixture'), qq_music_credential: encrypted('credential-fixture'),
      'music-plugin:qq:secret:cookie': encrypted('shadow-cookie'),
      netease_cookie: encrypted('netease-fixture'),
      'plugin:qq:configuration:locale': '"zh"', 'plugin:qq:storage:page': '3',
      'music-plugin:netease:enabled': 'false', 'music-plugin:netease:secret:other': encrypted('extra'),
      'music-plugin:uninstalled:secret:apikey': encrypted('archived'),
      'unrelated': 'private-value',
    });
    plugin(root, 'qq');
    plugin(root, 'netease', true);
    const source = path.join(root, 'state.sqlite3');
    const original = fs.readFileSync(source);
    const accounts = collectNativeAccountsFromSource(root);
    expect(accounts.dav).toEqual(dav);
    expect(accounts.drive).toEqual({ clientId: 'fixture.apps.googleusercontent.com' });
    expect(accounts.tokens).toEqual({ refreshToken: 'fake-token', expiresAt: 1900000000123 });
    expect(accounts.plugins).toHaveLength(2);
    const qq = accounts.plugins.find(p => p.id === 'qq')!;
    expect(qq.secrets).toEqual({ cookie: 'qq-fixture', credential: 'credential-fixture' });
    expect(qq.settings).toEqual({ 'plugin:qq:configuration:locale': '"zh"', 'plugin:qq:storage:page': '3' });
    expect(qq.digest).toBe(createHash('sha256').update(code).digest('hex'));
    expect(Buffer.from(qq.source, 'base64').toString()).toEqual(code);
    expect(accounts.plugins.find(p => p.id === 'netease')?.secrets).toEqual({ cookie: 'netease-fixture', other: 'extra' });
    expect(accounts.unbound).toEqual([{ id: 'uninstalled', settings: {}, secrets: { apikey: 'archived' } }]);
    expect(JSON.stringify(accounts)).not.toContain('private-value');
    expect(accounts.plugins.every(p => !p.enabled)).toBe(true);
    enablePreviouslyTrusted(accounts);
    expect(accounts.plugins.filter(p => p.enabled).map(p => p.id)).toEqual(['qq']);
    expect(fs.readFileSync(source)).toEqual(original);
    expect(fs.readdirSync(root).sort()).toEqual(['music-plugins', 'plugin', 'state.sqlite3']);
  });

  it('transfers an actual platform package installation with its raw manifest, private settings and secret fields', () => {
    const root = fixture({
      'plugin:translator:configuration:temperature': '0.5',
      'plugin:translator:storage:layout': '{"split":true}',
      'music-plugin:translator:secret:apikey': encrypted('fixture-secret'),
    });
    const registry = new MusicPluginRegistry({
      installedDirectory: path.join(root, 'plugin'),
      isEnabled: () => false, setEnabled: () => {},
      host: () => { throw new Error('Importer must not start a guest'); },
    });
    const manifest = {
      manifestVersion: 1, id: 'translator', name: 'Translation', version: '1.0.0', main: 'bundle.cjs',
      coreApi: '^1.0.0', extensionApis: { 'lyrics.translation': '^1.0.0' }, permissions: { secrets: 'own' },
      contributes: {
        providers: [{ type: 'lyrics.translation', id: 'default', name: 'Translation' }],
        configuration: {
          apikey: { title: 'Key', type: 'string', format: 'secret', default: '' },
          temperature: { title: 'Temperature', type: 'number', default: 1 },
        },
      },
    };
    const entry = 'if (module.exports) return;\n' + code;
    const sha256 = createHash('sha256').update(entry).digest('hex');
    registry.installPackage(Buffer.from(JSON.stringify({ manifest, code: entry, sha256 })));
    const accounts = collectNativeAccountsFromSource(root);
    expect(accounts.plugins).toHaveLength(1);
    expect(accounts.plugins[0]).toMatchObject({
      id: 'translator', manifest, digest: sha256, capabilities: [], requiresCookie: false, enabled: false,
      secrets: { apikey: 'fixture-secret' },
      settings: { 'plugin:translator:configuration:temperature': '0.5', 'plugin:translator:storage:layout': '{"split":true}' },
    });
    expect(accounts.plugins[0]?.manifest).not.toHaveProperty('platform');
    expect(accounts.unbound).toEqual([]);
  });

  it('aborts when a credential is unreadable and removes input from the error', () => {
    const root = fixture({ 'webdav-config': encrypted('not-json-private-value') });
    expect(() => collectNativeAccountsFromSource(root)).toThrow(/^Unable to migrate saved credentials or installed plugins$/);
    crypto.isEncryptionAvailable.mockReturnValueOnce(false);
    expect(() => collectNativeAccountsFromSource(root)).toThrow(/Unable to migrate/);
  });

  it('rejects mismatched package identities, corrupt code and entries outside the package', () => {
    const root = fixture({});
    const dir = plugin(root, 'qq');
    const manifestFile = path.join(dir, 'manifest.json');
    const manifest = fs.readFileSync(manifestFile, 'utf8');
    fs.writeFileSync(path.join(root, 'unexpected.cjs'), code);
    fs.writeFileSync(manifestFile, manifest.replace('main.cjs', '../../unexpected.cjs'));
    expect(() => collectNativeAccountsFromSource(root)).toThrow(/Unable to migrate/);
    fs.writeFileSync(manifestFile, manifest);
    fs.writeFileSync(path.join(dir, 'main.cjs'), 'module.exports = (');
    expect(() => collectNativeAccountsFromSource(root)).toThrow(/Unable to migrate/);
    fs.writeFileSync(path.join(dir, 'main.cjs'), code);
    fs.renameSync(dir, path.join(root, 'plugin', 'other'));
    expect(() => collectNativeAccountsFromSource(root)).toThrow(/Unable to migrate/);
  });
});

describe('macOS migration assistant', () => {
  it('sends only validated packages and permanent cloud references to the native app', () => {
    const root = fixture({
      qq_music_cookie: encrypted('cookie'), qq_music_credential: encrypted('credential'),
      netease_cookie: encrypted('uninstalled'), 'music-plugin:qq:enabled': 'false',
      'plugin:qq:storage:page': '3',
      'webdav-config': encrypted(JSON.stringify({ serverUrl: 'https://dav.invalid', username: 'test', password: 'test' })),
    });
    plugin(root, 'qq');
    const broken = plugin(root, 'broken');
    fs.unlinkSync(path.join(broken, 'main.cjs'));
    const db = new DatabaseSync(path.join(root, 'state.sqlite3'));
    db.exec('CREATE TABLE tracks (slot_id TEXT, position INTEGER, record_json TEXT)');
    const write = db.prepare("INSERT INTO tracks VALUES('cloud',?,?)");
    write.run(2, JSON.stringify({ source: 'gdrive', gdriveFileId: 'abc123', fileName: 'sample.flac', audioUrl: 'temporary' }));
    write.run(1, JSON.stringify({ source: 'webdav', webdavPath: '/dir/song.mp3', headers: { Authorization: 'private' } }));
    db.close();
    const data = collectMacAccountsFromSource(root);
    expect(data.cloud).toEqual([{ webdavPath: '/dir/song.mp3' }, { gdriveFileId: 'abc123', fileName: 'sample.flac' }]);
    expect(data.plugins).toHaveLength(1);
    expect(data.plugins[0]).toMatchObject({
      id: 'qq', wasEnabled: false, secrets: { cookie: 'cookie', credential: 'credential' },
      settings: { 'plugin:qq:storage:page': '3' },
    });
    expect(JSON.parse(Buffer.from(data.plugins[0]!.manifestData, 'base64').toString()).id).toBe('qq');
    expect(JSON.stringify(data)).not.toContain('uninstalled');
    expect(data.skipped).toBe(2);
    expect(() => collectNativeAccountsFromSource(root)).toThrow();
  });

  it('preserves queue positions and playlist edits only for installed plugins', () => {
    const root = fixture({ 'playlist-overrides': JSON.stringify({
      'qq:123': { hidden: true, name: 'Mine', coverUrl: 'data:image/png;base64,YQ==' },
      'qq:456': { name: 'Other', coverUrl: 'https://private.invalid/art' },
      'orphan:42': { name: 'uninstalled' },
    }) });
    plugin(root, 'qq');
    const db = new DatabaseSync(path.join(root, 'state.sqlite3'));
    db.exec('CREATE TABLE workspace_state(singleton INTEGER,playback_json TEXT); CREATE TABLE tracks(slot_id TEXT,position INTEGER,record_json TEXT)');
    db.prepare('INSERT INTO workspace_state VALUES(1,?)').run(JSON.stringify({ _json: JSON.stringify({
      activeSlotId: 'playlist', playlistSlot: { currentTrackIndex: 2, currentTime: 8.5 },
    }) }));
    const insert = db.prepare('INSERT INTO tracks VALUES(?,?,?)');
    insert.run('playlist', 0, JSON.stringify({ source: 'qq', songmid: 'https://private.invalid/a' }));
    insert.run('playlist', 2, JSON.stringify({ source: 'qq', songmid: 'two', title: 'Second', headers: { Cookie: 'private' } }));
    insert.run('online', 1, JSON.stringify({ source: 'qq', songmid: 'one', audioUrl: 'private' }));
    insert.run('online', 2, JSON.stringify({ source: 'orphan', songmid: 'uninstalled' }));
    db.close();
    const data = collectMacAccountsFromSource(root);
    expect(data.plugins[0]?.library?.tracks).toMatchObject([
      { slot: 'online', position: 1, mid: 'one' },
      { slot: 'playlist', position: 2, mid: 'two', resume: 8.5 },
    ]);
    expect(data.plugins[0]?.library?.edits).toEqual([
      { id: '123', hidden: true, name: 'Mine', cover: 'YQ==' },
      { id: '456', hidden: false, name: 'Other' },
    ]);
    expect(JSON.stringify(data)).not.toMatch(/private|uninstalled/);
  });

  it('isolates malformed account fields and never forwards unrelated settings', () => {
    const root = fixture({
      'webdav-config': encrypted(JSON.stringify({ serverUrl: 'https://dav.invalid', username: {}, password: 'bad' })),
      'gdrive-config': encrypted(JSON.stringify({ clientId: 'fixture', extra: 'unrelated' })),
    });
    const data = collectMacAccountsFromSource(root);
    expect(data.dav).toBeNull();
    expect(JSON.parse(JSON.stringify(data.drive))).toEqual({ clientId: 'fixture' });
    expect(data.skipped).toBe(1);
  });

  it('does not pair tokens or plugin credentials with incomplete account data', () => {
    const root = fixture({
      'gdrive-config': 'enc:malformed',
      'gdrive-oauth-tokens': encrypted(JSON.stringify({ refreshToken: 'orphan' })),
      qq_music_cookie: 'enc:invalid', qq_music_credential: encrypted('orphan'),
    });
    plugin(root, 'qq');
    const data = collectMacAccountsFromSource(root);
    expect(data.drive).toBeNull();
    expect(data.tokens).toBeNull();
    expect(data.plugins).toEqual([]);
    expect(JSON.stringify(data)).not.toContain('orphan');
    expect(data.skipped).toBe(2);
  });
});

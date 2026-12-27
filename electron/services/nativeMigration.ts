import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { compileFunction } from 'node:vm';
import { USER_DATA_SCHEMA_VERSION } from '../../src/shared/persistencePolicy';
import { userStateCrypto } from './persistence/userStateCrypto';
import { LEGACY_SECRET_KEYS, pluginDataSnapshot } from './plugins/pluginCredentials';
import { PLUGIN_ID } from './plugins/pluginManifest';
import { validateMusicPluginManifest } from './plugins/musicPluginRegistry';

const MiB = 1024 * 1024;

function directory(folder: string): void {
  const stat = fs.lstatSync(folder);
  if (!stat.isDirectory() || stat.isSymbolicLink()) throw new Error('Invalid directory');
}

function regularFile(file: string): fs.Stats {
  const stat = fs.lstatSync(file);
  if (!stat.isFile() || stat.isSymbolicLink() || stat.nlink !== 1) throw new Error('Invalid file');
  return stat;
}

interface CloudReference {
  resume?: number;
  webdavPath?: string;
  gdriveFileId?: string;
  gdriveLrcFileId?: string;
  fileName?: string;
}

interface QueueEntry {
  slot: string;
  position: number;
  mid: string;
  title: string;
  artist: string;
  album: string;
  duration: number;
  resume?: number;
}

interface PlaylistEdit {
  id: string;
  name?: string;
  hidden: boolean;
  cover?: string;
}

type RemoteLibrary = { tracks: QueueEntry[]; edits: PlaylistEdit[] };

function objectOf(value: unknown): Record<string, unknown> {
  if (typeof value === 'string') {
    try { value = JSON.parse(value); } catch { return {}; }
  }
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

function text(value: unknown, limit = 512) {
  return typeof value === 'string' && value.length <= limit ? value.trim() : '';
}

// Read only permanent file identities in the same SQLite snapshot as the
// credentials. URLs, headers, cover caches and plugin streams are not portable.
function readQueues(db: DatabaseSync, cloud: CloudReference[], libraries: Map<string, RemoteLibrary>): void {
  function library(id: string) {
    if (!libraries.has(id)) libraries.set(id, { tracks: [], edits: [] });
    return libraries.get(id)!;
  }
  const edits = db.prepare("SELECT value FROM settings WHERE key='playlist-overrides' AND length(value)<=16777216").get();
  for (const [key, raw] of Object.entries(objectOf(edits?.['value']))) {
    const split = key.indexOf(':');
    const plugin = key.slice(0, split), id = key.slice(split + 1);
    if (split < 1 || !PLUGIN_ID.test(plugin) || !id || id.length > 512) continue;
    const item = objectOf(raw);
    const name = text(item['name']);
    const url = text(item['coverUrl'], 4 * MiB);
    const cover = /^data:image\/(?:png|jpeg|webp);base64,([a-zA-Z0-9+/]+=*)$/i.exec(url)?.[1];
    library(plugin).edits.push({ id, hidden: item['hidden'] === true,
      ...(name ? { name } : {}), ...(cover ? { cover } : {}) });
  }
  let workspace: Record<string, unknown> = {};
  if (db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='workspace_state'").get()) {
    const row = db.prepare('SELECT playback_json FROM workspace_state WHERE singleton=1').get();
    const wrapper = objectOf(row?.['playback_json']);
    workspace = objectOf(wrapper['_json'] ?? wrapper);
  }
  const active = text(workspace['activeSlotId']);
  const state = objectOf(workspace[active + 'Slot'] ?? workspace[active]);
  const elapsed = state['currentTime'];
  if (!db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='tracks'").get()) return;
  let bytes = 0;
  for (const row of db.prepare("SELECT slot_id, position, record_json FROM tracks WHERE slot_id IN ('cloud','online','playlist') ORDER BY slot_id, position").iterate()) {
    const slot = text(row['slot_id']), position = row['position'];
    if (typeof position !== 'number' || !Number.isSafeInteger(position) || position < 0) continue;
    const raw = row['record_json'];
    if (typeof raw !== 'string' || raw.length > 64 * 1024) continue;
    let track: Record<string, unknown>;
    try { track = JSON.parse(raw); } catch { continue; }
    if (!track || typeof track !== 'object') continue;
    bytes += Buffer.byteLength(raw);
    if (bytes > 64 * MiB) throw new Error('Remote index too large');
    const resume = active === slot && state['currentTrackIndex'] === position
      ? { resume: typeof elapsed === 'number' && Number.isFinite(elapsed) ? Math.max(0, Math.min(86400, elapsed)) : 0 } : {};
    if (slot !== 'cloud') {
      const source = text(track['source']), mid = text(track['songmid']);
      if (!PLUGIN_ID.test(source) || !mid || /[/?#\s\\]/.test(mid)) continue;
      const duration = track['duration'];
      library(source).tracks.push({ slot, position, mid, ...resume,
        title: text(track['title']) || text(track['fileName']) || mid,
        artist: text(track['artist']), album: text(track['album']),
        duration: typeof duration === 'number' && Number.isFinite(duration) ? Math.max(0, duration) : 0 });
      continue;
    }
    const dav = track['webdavPath'], id = track['gdriveFileId'], name = track['fileName'], lyrics = track['gdriveLrcFileId'];
    if (track['source'] === 'webdav' && typeof dav === 'string' && dav.length <= 8192) {
      cloud.push({ ...resume, webdavPath: dav });
    } else if (track['source'] === 'gdrive' && typeof id === 'string' && typeof name === 'string') {
      cloud.push({ ...resume, gdriveFileId: id, fileName: name, ...(typeof lyrics === 'string' ? { gdriveLrcFileId: lyrics } : {}) });
    } else continue;
  }
}

/** Do not initialize the normal repository. It may import, repair or rewrite state. */
function readSettings(root: string, failed?: Set<string>, mac?: { cloud: CloudReference[]; libraries: Map<string, RemoteLibrary> }): Record<string, string> {
  const file = path.join(root, 'state.sqlite3');
  regularFile(file);
  const db = new DatabaseSync(file, { readOnly: true, timeout: 5000 });
  try {
    db.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN');
    if (db.prepare('PRAGMA user_version').get()?.['user_version'] !== USER_DATA_SCHEMA_VERSION) {
      throw new Error('Unknown state schema');
    }
    const aliases = Object.values(LEGACY_SECRET_KEYS).flatMap(Object.values);
    const keys = ['webdav-config', 'gdrive-config', 'gdrive-oauth-tokens', ...aliases];
    const rows = db.prepare(`SELECT key,value FROM settings
      WHERE key IN (${keys.map(() => '?').join(',')}) OR key GLOB 'plugin:*'
      OR key GLOB 'music-plugin:*:secret:*' OR key GLOB 'music-plugin:*:enabled'`);
    const settings: Record<string, string> = Object.create(null);
    let bytes = 0;
    for (const { key, value } of rows.iterate(...keys)) {
      if (typeof key !== 'string' || typeof value !== 'string' || key.length > 256 || value.length > 2 * MiB) {
        throw new Error('Invalid account setting');
      }
      bytes += Buffer.byteLength(key) + Buffer.byteLength(value);
      if (bytes > 128 * MiB) throw new Error('Account data too large');
      try {
        settings[key] = userStateCrypto.decodeSetting(key, value);
      } catch (error) {
        if (!failed) throw error;
        failed.add(key);
      }
    }
    if (mac) readQueues(db, mac.cloud, mac.libraries);
    return settings;
  } finally {
    db.close();
  }
}

function readPackageFile(file: string, limit: number): Buffer {
  const stat = regularFile(file);
  if (stat.size < 1 || stat.size > limit) throw new Error('Invalid plugin size');
  const fd = fs.openSync(file, 'r');
  try {
    const opened = fs.fstatSync(fd);
    if (stat.ino !== opened.ino || stat.dev !== opened.dev || stat.size !== opened.size) throw new Error('Plugin changed');
    const bytes = Buffer.alloc(stat.size);
    if (fs.readSync(fd, bytes) !== bytes.length || fs.fstatSync(fd).size !== bytes.length) throw new Error('Plugin changed');
    return bytes;
  } finally {
    fs.closeSync(fd);
  }
}

function readPackage(folder: string, id: string, settings: Record<string, string>) {
  directory(folder);
  const decoder = new TextDecoder('utf-8', { fatal: true });
  const manifest = JSON.parse(decoder.decode(readPackageFile(path.join(folder, 'manifest.json'), 64 * 1024))) as unknown;
  const info = validateMusicPluginManifest(manifest);
  if (info.id !== id || ['local', 'webdav', 'gdrive'].includes(id) || info.name.length > 256 ||
      Object.hasOwn(manifest as object, 'platform') || !/^[\w.-]{1,250}\.cjs$/.test(info.main)) {
    throw new Error('Invalid plugin');
  }
  const source = readPackageFile(path.join(folder, info.main), 20 * MiB);
  if (source.includes(0)) throw new Error('Invalid plugin entry');
  // Syntax-check a CommonJS body (including top-level returns) without calling
  // the function, resolving imports or loading the plugin.
  compileFunction(decoder.decode(source).replace(/^#!.*/, ''), ['exports', 'require', 'module', '__filename', '__dirname'],
    { filename: info.main });
  const state = settings[`music-plugin:${id}:enabled`];
  if (state !== undefined && state !== 'true' && state !== 'false') throw new Error('Invalid plugin state');
  return {
    id, name: info.name, version: info.version, main: info.main, manifest, capabilities: info.capabilities,
    requiresCookie: info.requiresCookie, wasEnabled: state !== 'false', enabled: false,
    source: source.toString('base64'), digest: createHash('sha256').update(source).digest('hex'),
    ...pluginDataSnapshot(id, settings),
  };
}

function collect(root: string, mac: boolean) {
  directory(root);
  const failed = new Set<string>();
  const cloud: CloudReference[] = [];
  const libraries = new Map<string, RemoteLibrary>();
  const settings = readSettings(root, mac ? failed : undefined, mac ? { cloud, libraries } : undefined);
  const excluded = new Set<string>();
  const plugins: ReturnType<typeof readPackage>[] = [];
  const installed = new Set<string>();
  let size = 0;
  // Mirror prepareMusicPluginDirectory's precedence without moving the old files.
  for (const name of ['plugin', 'music-plugins']) {
    const folder = path.join(root, name);
    if (!fs.lstatSync(folder, { throwIfNoEntry: false })) continue;
    directory(folder);
    for (const item of fs.readdirSync(folder, { withFileTypes: true })) {
      const id = item.name;
      if (!PLUGIN_ID.test(id) || installed.has(id) || item.isFile()) continue;
      if (excluded.has(id)) continue;
      let plugin;
      try {
        const aliases = Object.values(LEGACY_SECRET_KEYS[id] ?? {});
        if ([...failed].some(key => aliases.includes(key) || key.startsWith(`music-plugin:${id}:secret:`))) {
          throw new Error('Incomplete plugin account');
        }
        plugin = readPackage(path.join(folder, id), id, settings);
      } catch (error) {
        if (!mac) throw error;
        excluded.add(id);
        continue;
      }
      size += plugin.source.length;
      if (size > 128 * MiB) throw new Error('Plugin data too large');
      plugins.push(plugin);
      installed.add(id);
    }
  }

  // Credentials left behind by an uninstall must never silently attach to a
  // future package claiming the same id. Archive them separately under DPAPI.
  const owners = new Set(Object.keys(LEGACY_SECRET_KEYS));
  for (const key of Object.keys(settings)) {
    if (!key.startsWith('plugin:') && !key.startsWith('music-plugin:')) continue;
    const [kind, id, area, field, extra] = key.split(':');
    if (!id || !PLUGIN_ID.test(id) || (kind === 'music-plugin' &&
      !(area === 'secret' && field && PLUGIN_ID.test(field) && extra === undefined) &&
      !(area === 'enabled' && field === undefined))) {
      throw new Error('Invalid plugin data');
    }
    owners.add(id);
  }
  const unbound = [...owners].filter(id => !installed.has(id)).map(id => ({ id, ...pluginDataSnapshot(id, settings) }))
    .filter(data => Object.keys(data.settings).length || Object.values(data.secrets).some(Boolean));
  function object(key: string) {
    const raw = settings[key];
    if (!raw) return null;
    const value: unknown = JSON.parse(raw);
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid account');
    return value;
  }
  return { object, plugins, unbound, excluded, failed, cloud, libraries };
}

/** Only the signed macOS assistant sends this snapshot to its verified parent. */
export function collectMacAccountsFromSource(electronRoot: string) {
  try {
    const { object, plugins, unbound, excluded, failed, cloud, libraries } = collect(electronRoot, true);
    function account(key: string) {
      try {
        const value = object(key);
        if (!value) return null;
        const fields = value as Record<string, unknown>;
        const required = key === 'webdav-config' ? ['serverUrl', 'username', 'password']
          : key === 'gdrive-config' ? ['clientId'] : [];
        const optional = key === 'gdrive-config' ? ['folderId', 'folderName', 'clientSecret']
          : key === 'gdrive-oauth-tokens' ? ['scope', 'accessToken', 'refreshToken', 'accountEmail'] : [];
        if (required.some(name => typeof fields[name] !== 'string') ||
            optional.some(name => fields[name] != null && typeof fields[name] !== 'string') ||
            (key === 'gdrive-oauth-tokens' && fields['expiresAt'] != null && !Number.isFinite(fields['expiresAt']))) {
          throw new Error('Invalid account fields');
        }
        return Object.fromEntries([...required, ...optional, ...(key === 'gdrive-oauth-tokens' ? ['expiresAt'] : [])]
          .map(name => [name, fields[name]]));
      }
      catch { failed.add(key); return null; }
    }
    const dav = account('webdav-config');
    const drive = account('gdrive-config');
    const tokens = account('gdrive-oauth-tokens');
    const driveFailed = failed.has('gdrive-config') || failed.has('gdrive-oauth-tokens');
    // Never forward orphaned secrets. Preserve them only in the source profile.
    return {
      version: 1, cloud, dav, drive: driveFailed ? null : drive, tokens: driveFailed || !drive ? null : tokens,
      skipped: excluded.size + unbound.filter(item => !excluded.has(item.id)).length +
        Number(driveFailed || (!!tokens && !drive)) + Number(failed.has('webdav-config')),
      plugins: plugins.map(({ id, source, digest, manifest, secrets, settings, wasEnabled }) => ({
        id, source, digest, library: libraries.get(id), manifestData: Buffer.from(JSON.stringify(manifest)).toString('base64'),
        secrets, settings, wasEnabled,
      })),
    };
  } catch { throw new Error('Unable to read Electron account data'); }
}

/** Main process only. Deliver directly to the verified native importer over stdin. */
export function collectNativeAccountsFromSource(electronRoot: string) {
  try {
    const { object, plugins, unbound } = collect(electronRoot, false);
    return { version: 1, dav: object('webdav-config'), drive: object('gdrive-config'),
      tokens: object('gdrive-oauth-tokens'), plugins, unbound };
  } catch {
    // JSON, SQLite, safeStorage and parser errors can contain data from the input.
    throw new Error('Unable to migrate saved credentials or installed plugins');
  }
}

/** Only after explicit approval of the packages in this exact snapshot. */
export function enablePreviouslyTrusted(accounts: ReturnType<typeof collectNativeAccountsFromSource>): void {
  for (const plugin of accounts.plugins) plugin.enabled = plugin.wasEnabled;
}

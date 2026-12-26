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

/** Do not initialize the normal repository. It may import, repair or rewrite state. */
function readSettings(root: string): Record<string, string> {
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
      settings[key] = userStateCrypto.decodeSetting(key, value);
    }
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

function collect(root: string) {
  directory(root);
  const settings = readSettings(root);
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
      const plugin = readPackage(path.join(folder, id), id, settings);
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
  return { version: 1, dav: object('webdav-config'), drive: object('gdrive-config'),
    tokens: object('gdrive-oauth-tokens'), plugins, unbound };
}

/** Main process only. Deliver directly to the verified native importer over stdin. */
export function collectNativeAccountsFromSource(electronRoot: string) {
  try {
    return collect(electronRoot);
  } catch {
    // JSON, SQLite, safeStorage and parser errors can contain data from the input.
    throw new Error('Unable to migrate saved credentials or installed plugins');
  }
}

/** Only after explicit approval of the packages in this exact snapshot. */
export function enablePreviouslyTrusted(accounts: ReturnType<typeof collectNativeAccountsFromSource>): void {
  for (const plugin of accounts.plugins) plugin.enabled = plugin.wasEnabled;
}

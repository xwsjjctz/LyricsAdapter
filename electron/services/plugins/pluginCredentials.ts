import type { PluginDataSnapshot } from '../../plugin-host/protocol';
import { PLUGIN_ID } from './pluginManifest';

export const LEGACY_SECRET_KEYS: Record<string, Record<string, string>> = {
  qq: { cookie: 'qq_music_cookie', credential: 'qq_music_credential' },
  netease: { cookie: 'netease_cookie' },
};

export function secretKey(id: string, name: string): string {
  if (!PLUGIN_ID.test(id) || !PLUGIN_ID.test(name)) throw new Error('Invalid plugin secret name');
  const legacy = Object.hasOwn(LEGACY_SECRET_KEYS, id) ? LEGACY_SECRET_KEYS[id]! : {};
  return Object.hasOwn(legacy, name) ? legacy[name]! : `music-plugin:${id}:secret:${name}`;
}

/** Both hosts use the same secret aliases and fully qualified plugin settings. */
export function pluginDataSnapshot(id: string, all: Record<string, string>): PluginDataSnapshot {
  const legacy = Object.hasOwn(LEGACY_SECRET_KEYS, id) ? LEGACY_SECRET_KEYS[id]! : {};
  const secrets: Record<string, string> = {};
  for (const [name, key] of Object.entries(legacy)) if (all[key] !== undefined) secrets[name] = all[key];
  const secretPrefix = `music-plugin:${id}:secret:`;
  const settingPrefix = `plugin:${id}:`;
  const settings: Record<string, string> = {};
  for (const [key, value] of Object.entries(all)) {
    if (key.startsWith(secretPrefix)) {
      const name = key.slice(secretPrefix.length);
      if (!Object.hasOwn(legacy, name)) secrets[name] = value;
    } else if (key.startsWith(settingPrefix)) settings[key] = value;
  }
  return { secrets, settings };
}

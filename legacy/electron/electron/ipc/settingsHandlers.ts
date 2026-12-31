/**
 * IPC handlers for the file‑based settings store.
 *
 * Exposes get/set/setMany/getAll/delete/replaceAll operations on the main‑process
 * SQLite user state (~/.la/state.sqlite3). Sensitive fields are transparently
 * encrypted/decrypted via Electron safeStorage.
 *
 * Compatible with the unified origin (app://localhost) from Plan A.
 */
import { settingsStore } from '../services/persistence/settingsStore';
import { logger } from '../logger';
import {
  filterRendererVisibleSettings,
  isMainProcessOnlySettingKey,
} from '../../src/shared/persistencePolicy';
import { typedIpcSchemas } from './typedSchemas';
import { errorMessage, fail, ok, parsePayload } from './typedResult';
import { handleIpc } from './ipcMainTyped';

const RESTRICTED_SETTING_ERROR = 'Setting is restricted to the main process';

export function registerSettingsHandlers(onChanged?: (keys: string[] | null, senderId: number) => void): void {
  settingsStore.initialize();

  const persist = (operation: () => boolean, keys: string[] | null, senderId: number) => {
    try {
      if (!operation()) return fail('Failed to persist settings');
      onChanged?.(keys, senderId);
      return ok(undefined);
    } catch (error) {
      return fail(errorMessage(error));
    }
  };

  handleIpc('ipc:settings:get', (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.settingsGet, payload);
    if (!parsed.ok) return parsed;
    if (isMainProcessOnlySettingKey(parsed.data.key)) {
      return fail(RESTRICTED_SETTING_ERROR);
    }
    try {
      return ok(settingsStore.get(parsed.data.key));
    } catch (error) {
      return fail(errorMessage(error));
    }
  });

  handleIpc('ipc:settings:getAll', () => {
    try {
      return ok(filterRendererVisibleSettings(settingsStore.getAll()));
    } catch (error) {
      return fail(errorMessage(error));
    }
  });

  handleIpc('ipc:settings:set', (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.settingsSet, payload);
    if (!parsed.ok) return parsed;
    if (isMainProcessOnlySettingKey(parsed.data.key)) {
      return fail(RESTRICTED_SETTING_ERROR);
    }
    return persist(() => settingsStore.set(parsed.data.key, parsed.data.value), [parsed.data.key], _event.sender.id);
  });

  handleIpc('ipc:settings:setMany', (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.settingsEntries, payload);
    if (!parsed.ok) return parsed;
    if (Object.keys(parsed.data.entries).some(isMainProcessOnlySettingKey)) {
      return fail(RESTRICTED_SETTING_ERROR);
    }
    return persist(() => settingsStore.setMany(parsed.data.entries), Object.keys(parsed.data.entries), _event.sender.id);
  });

  handleIpc('ipc:settings:delete', (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.settingsGet, payload);
    if (!parsed.ok) return parsed;
    if (isMainProcessOnlySettingKey(parsed.data.key)) {
      return fail(RESTRICTED_SETTING_ERROR);
    }
    return persist(() => settingsStore.delete(parsed.data.key), [parsed.data.key], _event.sender.id);
  });

  handleIpc('ipc:settings:replaceAll', (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.settingsEntries, payload);
    if (!parsed.ok) return parsed;
    if (Object.keys(parsed.data.entries).some(isMainProcessOnlySettingKey)) {
      return fail(RESTRICTED_SETTING_ERROR);
    }
    // Preserve main-process-only secrets so a renderer replaceAll cannot wipe them.
    const preservedMainOnly = Object.fromEntries(
      Object.entries(settingsStore.getAll()).filter(([key]) => isMainProcessOnlySettingKey(key)),
    );
    const mergedEntries = { ...preservedMainOnly, ...parsed.data.entries };
    return persist(() => settingsStore.replaceAll(mergedEntries), null, _event.sender.id);
  });

  logger.info('[SettingsHandlers] Registered typed channels (store path: ' + settingsStore.getDirectoryPath() + ')');
}

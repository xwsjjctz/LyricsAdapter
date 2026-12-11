import { app, dialog } from 'electron';
import fs from 'fs';
import path from 'path';
import { logger } from '../logger';
import { typedIpcSchemas } from './typedSchemas';
import { doLoadLibraryIndex, doSaveLibraryIndex } from '../services/persistence/libraryIndexFiles';
import { fail, ok, parsePayload } from './typedResult';
import { basicAuthorization, webdavAuthorization } from '../services/webdavCredentials';
import type { IpcResult } from '../../src/types/typedIpc';
import type { WebdavCredentialMode } from '../../src/shared/ipcContract';
import {
  doWebdavDelete,
  doWebdavGetRange,
  doWebdavGetRedirect,
  doWebdavMkcol,
  doWebdavPropfind,
  doWebdavPut,
} from './core/webdavCore';
import { handleIpc } from './ipcMainTyped';
import { collectImportableAudio } from '../services/audioFolderScan';
import { IMPORTABLE_AUDIO_EXTENSIONS, type AudioPathScan } from '../../src/shared/audioFormats';
import { gdriveAuth, GDriveAuthError } from '../services/gdriveAuth';
import { gdriveClient } from '../services/gdriveClient';

const AUDIO_EXTENSIONS = new Set(['.mp3', '.flac', '.m4a', '.wav', '.ogg', '.aac']);
const selectedAudioPaths = new Set<string>();

function toArrayBuffer(buffer: Buffer): ArrayBuffer {
  return buffer.buffer.slice(buffer.byteOffset, buffer.byteOffset + buffer.byteLength) as ArrayBuffer;
}

export function isAudioPath(filePath: string): boolean {
  return AUDIO_EXTENSIONS.has(path.extname(filePath).toLowerCase());
}

function resolveUserDataPath(...segments: string[]): string {
  return path.resolve(app.getPath('userData'), ...segments);
}

function isInside(parent: string, candidate: string): boolean {
  const relative = path.relative(parent, candidate);
  return relative === '' || (!!relative && !relative.startsWith('..') && !path.isAbsolute(relative));
}

export function allowAudioPath(filePath: string): void {
  const resolved = path.resolve(filePath);
  if (isAudioPath(resolved)) {
    selectedAudioPaths.add(resolved);
  }
}

export function canReadAudioPath(filePath: string): boolean {
  const resolved = path.resolve(filePath);
  return isAudioPath(resolved) && (selectedAudioPaths.has(resolved) || isInside(resolveUserDataPath('audio'), resolved));
}

/** Finds the importable audio under the given files and folders and admits it to the allowlist. */
async function scanAndAllowAudio(roots: readonly string[]): Promise<IpcResult<AudioPathScan>> {
  try {
    const scan = await collectImportableAudio(roots);
    for (const filePath of scan.filePaths) allowAudioPath(filePath);
    return ok(scan);
  } catch (error) {
    logger.error('[TypedIPC] Audio folder scan failed:', error);
    return fail((error as Error).message);
  }
}

/** Resolves the request's credentials in the main process before calling WebDAV. */
async function withWebdavAuthorization<T>(
  request: { url: string; credentials: WebdavCredentialMode },
  run: (authorization: string) => Promise<IpcResult<T>>,
): Promise<IpcResult<T>> {
  let authorization: string;
  try {
    authorization = webdavAuthorization(request.url, request.credentials);
  } catch (error) {
    return fail((error as Error).message);
  }
  return run(authorization);
}

export function registerTypedIpcHandlers(): void {
  handleIpc('ipc:file:selectAudio', async () => {
    const result = await dialog.showOpenDialog({
      properties: ['openFile', 'multiSelections'],
      filters: [
        { name: 'Audio Files', extensions: IMPORTABLE_AUDIO_EXTENSIONS.map(extension => extension.slice(1)) },
      ],
    });

    for (const filePath of result.filePaths) {
      if (isAudioPath(filePath)) {
        allowAudioPath(filePath);
      }
    }

    return ok({ canceled: result.canceled, filePaths: result.filePaths.filter(isAudioPath) });
  });

  handleIpc('ipc:file:selectAudioFolder', async () => {
    const result = await dialog.showOpenDialog({ properties: ['openDirectory', 'multiSelections'] });
    if (result.canceled || result.filePaths.length === 0) {
      return ok({ canceled: true, filePaths: [], truncated: false });
    }
    const scan = await scanAndAllowAudio(result.filePaths);
    return scan.ok ? ok({ canceled: false, ...scan.data }) : scan;
  });

  handleIpc('ipc:file:expandAudioPaths', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.audioPaths, payload);
    if (!parsed.ok) return parsed;
    // A drop always yields absolute paths; anything else is not one.
    return scanAndAllowAudio(parsed.data.paths.filter(candidate => path.isAbsolute(candidate)));
  });

  handleIpc('ipc:file:readAudio', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.filePath, payload);
    if (!parsed.ok) return parsed;

    const filePath = path.resolve(parsed.data.filePath);
    if (!canReadAudioPath(filePath)) {
      return fail('Audio path is outside the selected or app-managed allowlist');
    }
    if (!isAudioPath(filePath)) {
      return fail('Only audio files can be read through ipc.file.readAudio');
    }
    try {
      // Whole tracks can be tens of MB; read off the main thread so playback,
      // other IPC and the status-item lyrics keep running meanwhile.
      return ok({ data: toArrayBuffer(await fs.promises.readFile(filePath)) });
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
        return fail('Audio file not found');
      }
      logger.error('[TypedIPC] readAudio failed:', error);
      return fail((error as Error).message);
    }
  });

  handleIpc('ipc:file:allowAudioPath', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.filePath, payload);
    if (!parsed.ok) return parsed;

    if (!isAudioPath(parsed.data.filePath)) {
      return fail('Only audio paths can be added to the file allowlist');
    }
    allowAudioPath(parsed.data.filePath);
    return ok(undefined);
  });

  handleIpc('ipc:library:loadIndex', async () => {
    return doLoadLibraryIndex();
  });

  handleIpc('ipc:library:saveIndex', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.library, payload);
    if (!parsed.ok) return parsed;
    return doSaveLibraryIndex(parsed.data);
  });

  handleIpc('ipc:webdav:propfind', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavPropfind, payload);
    if (!parsed.ok) return parsed;
    return withWebdavAuthorization(parsed.data, header => doWebdavPropfind(parsed.data.url, header, parsed.data.depth));
  });

  handleIpc('ipc:webdav:getRange', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavRange, payload);
    if (!parsed.ok) return parsed;
    return withWebdavAuthorization(parsed.data, header => doWebdavGetRange(parsed.data.url, header, parsed.data.start, parsed.data.end));
  });

  handleIpc('ipc:webdav:put', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavPut, payload);
    if (!parsed.ok) return parsed;
    return withWebdavAuthorization(parsed.data, header => doWebdavPut(parsed.data.url, header, parsed.data.data, parsed.data.contentType));
  });

  handleIpc('ipc:webdav:delete', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavDelete, payload);
    if (!parsed.ok) return parsed;
    return withWebdavAuthorization(parsed.data, header => doWebdavDelete(parsed.data.url, header));
  });

  handleIpc('ipc:webdav:getRedirect', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavGetRedirect, payload);
    if (!parsed.ok) return parsed;
    return withWebdavAuthorization(parsed.data, header => doWebdavGetRedirect(parsed.data.url, header));
  });

  handleIpc('ipc:webdav:mkcol', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavMkcol, payload);
    if (!parsed.ok) return parsed;
    return withWebdavAuthorization(parsed.data, header => doWebdavMkcol(parsed.data.url, header));
  });

  handleIpc('ipc:webdav:test', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.webdavTest, payload);
    if (!parsed.ok) return parsed;
    const result = await doWebdavPropfind(parsed.data.serverUrl, basicAuthorization(parsed.data), '0');
    return result.ok ? ok(undefined) : result;
  });

  // ---- Google Drive BYO OAuth & API channels ------------------------------
  const formatGDriveError = (error: unknown): string => {
    if (error instanceof GDriveAuthError) {
      return `[${error.code}] ${error.message}`;
    }
    return error instanceof Error ? error.message : String(error);
  };

  handleIpc('ipc:gdrive:getStatus', () => {
    try {
      return ok(gdriveAuth.getStatus());
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:saveConfig', (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveSaveConfig, payload);
    if (!parsed.ok) return parsed;
    try {
      const before = gdriveAuth.getStatus();
      const status = gdriveAuth.saveConfig(parsed.data);
      // A scan started for the previous account/folder must not finish and be
      // applied against the new configuration.
      if (before.clientId !== status.clientId
        || before.hasClientSecret !== status.hasClientSecret
        || before.folderId !== status.folderId) {
        gdriveClient.cancelScan();
      }
      return ok(status);
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:authorize', async () => {
    try {
      return ok(await gdriveAuth.authorize());
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:disconnect', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveDisconnect, payload);
    if (!parsed.ok) return parsed;
    // Stop any listing before the credentials it uses are revoked.
    gdriveClient.cancelScan();
    try {
      return ok(await gdriveAuth.disconnect(parsed.data));
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:listFolders', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveListFolders, payload);
    if (!parsed.ok) return parsed;
    try {
      const folders = await gdriveClient.listFolders(parsed.data?.parentId);
      return ok({ folders });
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:scanFolder', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveScanFolder, payload);
    if (!parsed.ok) return parsed;
    const folderId = parsed.data?.folderId ?? gdriveAuth.getSelectedFolderId();
    if (!folderId) {
      return fail('No Google Drive music folder selected');
    }
    try {
      // A new scan supersedes (aborts) the previous one inside the client.
      return ok(await gdriveClient.scanAudioFiles(folderId));
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:cancelScan', () => {
    try {
      return ok({ cancelled: gdriveClient.cancelScan() });
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:getRange', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveRange, payload);
    if (!parsed.ok) return parsed;
    try {
      const data = await gdriveClient.getRange(parsed.data.fileId, parsed.data.start, parsed.data.end);
      return ok({ data });
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:getText', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveText, payload);
    if (!parsed.ok) return parsed;
    try {
      const text = await gdriveClient.getTextFile(parsed.data.fileId);
      return ok({ text });
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  handleIpc('ipc:gdrive:checkChanges', async (_event, payload: unknown) => {
    const parsed = parsePayload(typedIpcSchemas.gdriveCheckChanges, payload);
    if (!parsed.ok) return parsed;
    try {
      return ok(await gdriveClient.checkChanges(parsed.data));
    } catch (error) {
      return fail(formatGDriveError(error));
    }
  });

  logger.info('[TypedIPC] handlers registered');
}

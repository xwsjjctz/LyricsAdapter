import type { SystemLyricsAction, SystemLyricsState } from './systemLyrics';
import type { FocusGlassState, FocusGlassAction, PlaybackSymbols } from './focusGlass';
import type { PlayerControlbarState, PlayerControlbarAction } from './playerControlbar';
import type { NativePaletteAction, NativePaletteState } from './nativePalette';
import type { NativeSettingsAction, NativeSettingsState } from './nativeSettings';
import type { PlaylistSwitcherAction, PlaylistSwitcherState } from './playlistSwitcher';
import type { NativeContextMenuRequest } from './nativeContextMenu';
import type { ApplicationMenuAction } from './applicationMenu';
import type { IpcInvoker } from '../shared/ipcContract';
import type { AudioPathScan } from '../shared/audioFormats';
import type { LyricsMatchQuery } from '../domain/lyricsMatch';
import type { OnlineLyricsResult } from '../shared/onlineMusic';
import type { CloudSourceFilterValue, CloudSourceMenuRequest } from '../shared/cloudSources';

export type IpcResult<T> =
  | { ok: true; data: T }
  | { ok: false; error: string };

export interface UserDataSnapshot {
  schemaVersion: 1;
  libraryInitialized: boolean;
  tracks: unknown[];
  settings: Record<string, string>;
  playback: Record<string, string>;
}

/** Read status for one physical persistence source during application bootstrap. */
export type StoreRead<T> =
  | { status: 'ready'; data: T }
  | { status: 'error'; error: string };

/**
 * Independent read results for the three stores used to restore the library.
 * One damaged source must not hide the other two from the renderer.
 */
export interface PersistenceBootstrap {
  settings: StoreRead<Record<string, string>>;
  userData: StoreRead<UserDataSnapshot>;
  libraryIndex: StoreRead<unknown>;
}

/** Renderer snapshot handed to the main process for the final close commit. */
export interface PersistenceCloseCommitRequest {
  libraryIndex: unknown;
  userData:
    | { mode: 'write'; tracks: unknown[] }
    | { mode: 'skip' };
}

export type PersistenceWriteOutcome =
  | { status: 'saved' }
  | { status: 'skipped'; reason: string }
  | { status: 'error'; error: string };

/** Per-source durability result. Partial failures remain observable to callers. */
export interface PersistenceCloseCommitResult {
  fullyPersisted: boolean;
  settings: PersistenceWriteOutcome;
  userData: PersistenceWriteOutcome;
  libraryIndex: PersistenceWriteOutcome;
}

export interface TypedElectronIPC {
  /** The macOS 26 settings sheet: AppKit draws it in the player window, React keeps its state. */
  nativeSettings?: {
    start: () => Promise<IpcResult<boolean>>;
    update: (state: NativeSettingsState) => Promise<IpcResult<void>>;
    stop: () => Promise<IpcResult<void>>;
    onAction: (callback: (action: NativeSettingsAction) => void) => () => void;
  };
  applicationMenu?: {
    onAction: (callback: (action: ApplicationMenuAction) => void) => () => void;
  };
  contextMenu?: {
    popup: (request: NativeContextMenuRequest) => Promise<IpcResult<string | null>>;
  };
  /** Native cloud-source menu (macOS); other platforms use the in-app dropdown. */
  ui?: {
    showCloudSourceMenu: (request: CloudSourceMenuRequest) => Promise<IpcResult<{ selected: CloudSourceFilterValue | null }>>;
  };
  playerControlbar?: {
    start: () => Promise<IpcResult<boolean>>;
    update: (state: PlayerControlbarState) => Promise<IpcResult<void>>;
    updateArtwork: (url: string | null) => Promise<IpcResult<void>>;
    stop: () => Promise<IpcResult<void>>;
    onAction: (callback: (action: PlayerControlbarAction) => void) => () => void;
  };
  nativePalette?: {
    start: () => Promise<IpcResult<boolean>>;
    update: (state: NativePaletteState) => Promise<IpcResult<void>>;
    stop: () => Promise<IpcResult<void>>;
    onAction: (callback: (action: NativePaletteAction) => void) => () => void;
  };
  playlistSwitcher?: {
    start: () => Promise<IpcResult<boolean>>;
    update: (state: PlaylistSwitcherState) => Promise<IpcResult<void>>;
    stop: () => Promise<IpcResult<void>>;
    onAction: (callback: (action: PlaylistSwitcherAction) => void) => () => void;
  };
  focusGlass?: {
    getPlaybackSymbols?: () => Promise<IpcResult<PlaybackSymbols>>;
    start: () => Promise<IpcResult<boolean>>;
    update: (state: FocusGlassState) => Promise<IpcResult<void>>;
    setBackdrop: (source: string | null) => Promise<IpcResult<void>>;
    stop: () => Promise<IpcResult<void>>;
    onAction: (callback: (action: FocusGlassAction) => void) => () => void;
    onBackdropLuminance: (callback: (luminance: number | null) => void) => () => void;
  };
  file: {
    selectAudio: () => Promise<IpcResult<{ canceled: boolean; filePaths: string[] }>>;
    /** Folder picker; resolves to the importable audio beneath the chosen folders. */
    selectAudioFolder: () => Promise<IpcResult<AudioPathScan & { canceled: boolean }>>;
    /** Importable audio beneath dropped files and folders, admitted to the audio allowlist. */
    expandAudioPaths: (paths: string[]) => Promise<IpcResult<AudioPathScan>>;
    readAudio: (filePath: string) => Promise<IpcResult<{ data: ArrayBuffer }>>;
    allowAudioPath: (filePath: string) => Promise<IpcResult<void>>;
  };
  lyrics: {
    /** Whether lyrics may be looked up online on the app's own initiative; false in end-to-end runs. */
    lookupAllowed: () => Promise<IpcResult<boolean>>;
    /** Lyrics from the community collection (AMLL TTML DB); null when it has none for the track. */
    matchCommunity: (query: LyricsMatchQuery) => Promise<IpcResult<OnlineLyricsResult | null>>;
  };
  library: {
    loadIndex: () => Promise<IpcResult<unknown>>;
    saveIndex: (library: unknown) => Promise<IpcResult<void>>;
  };
  /** Credentials are resolved in the main process; see ipcContract's WebdavCredentialMode. */
  webdav: {
    propfind: IpcInvoker<'ipc:webdav:propfind'>;
    getRange: IpcInvoker<'ipc:webdav:getRange'>;
    put: IpcInvoker<'ipc:webdav:put'>;
    delete: IpcInvoker<'ipc:webdav:delete'>;
    getRedirect: IpcInvoker<'ipc:webdav:getRedirect'>;
    mkcol: IpcInvoker<'ipc:webdav:mkcol'>;
    test: IpcInvoker<'ipc:webdav:test'>;
  };
  /** Google Drive OAuth & API channels (tokens and clientSecret stay in main process). */
  gdrive: {
    getStatus: IpcInvoker<'ipc:gdrive:getStatus'>;
    saveConfig: IpcInvoker<'ipc:gdrive:saveConfig'>;
    authorize: IpcInvoker<'ipc:gdrive:authorize'>;
    disconnect: IpcInvoker<'ipc:gdrive:disconnect'>;
    listFolders: IpcInvoker<'ipc:gdrive:listFolders'>;
    scanFolder: IpcInvoker<'ipc:gdrive:scanFolder'>;
    cancelScan: IpcInvoker<'ipc:gdrive:cancelScan'>;
    getRange: IpcInvoker<'ipc:gdrive:getRange'>;
    getText: IpcInvoker<'ipc:gdrive:getText'>;
  };
  settings: {
    onChanged?: (callback: (entries: Record<string, string | null>, replaced: boolean) => void) => () => void;
    get: (key: string) => Promise<IpcResult<string | undefined>>;
    getAll: () => Promise<IpcResult<Record<string, string>>>;
    set: (key: string, value: string) => Promise<IpcResult<void>>;
    setMany: (entries: Record<string, string>) => Promise<IpcResult<void>>;
    delete: (key: string) => Promise<IpcResult<void>>;
    replaceAll: (entries: Record<string, string>) => Promise<IpcResult<void>>;
  };
  userData: {
    load: () => Promise<IpcResult<UserDataSnapshot>>;
    saveLibraryState: (tracks: unknown[], playback: Record<string, string>) => Promise<IpcResult<void>>;
  };
  persistence: {
    loadBootstrap: () => Promise<IpcResult<PersistenceBootstrap>>;
    commitClose: (request: PersistenceCloseCommitRequest) => Promise<IpcResult<PersistenceCloseCommitResult>>;
  };
  systemLyrics: {
    update: (state: SystemLyricsState) => Promise<IpcResult<void>>;
    onAction: (callback: (action: SystemLyricsAction) => void) => () => void;
  };
}

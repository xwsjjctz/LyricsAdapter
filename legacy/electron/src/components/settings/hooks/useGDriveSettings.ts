import { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { getDesktopAPI } from '@/services/desktopAdapter';
import { logger } from '@/services/logger';
import { gdriveSyncService, type GDriveSyncState } from '@/services/gdrive/gdriveSyncService';
import { gdriveSyncErrorText } from '@/services/gdrive/syncErrorText';
import { cloudSources } from '@/services/cloud/cloudSources';
import type { GDriveFolderItem, GDriveStatus } from '@/shared/gdrive';
import { useSettingsMessage, type SettingsMessageState } from './useSettingsMessage';

/**
 * Owns the Google Drive settings form: bring-your-own OAuth client, loopback
 * sign-in, folder browsing and manual sync. Credentials never leave the main
 * process — this hook only ever sees the renderer-safe status (client id, a
 * "secret stored" flag, account e-mail), never a token or the secret itself.
 */

export interface GDriveFolderCrumb {
  id: string;
  name: string;
}

const ROOT_CRUMB: GDriveFolderCrumb = { id: 'root', name: 'My Drive' };

interface UseGDriveSettingsResult {
  /** False in the browser build, where Drive has no main process to hold tokens. */
  available: boolean;
  status: GDriveStatus | null;
  clientId: string;
  clientSecret: string;
  hasStoredSecret: boolean;
  folderId: string | null;
  folderName: string | null;
  /** Id of the folder the browser is showing; "use this folder" targets it. */
  currentFolderId: string;
  /** The browsed folder is already the music folder. */
  currentFolderSelected: boolean;
  crumbs: GDriveFolderCrumb[];
  folders: GDriveFolderItem[];
  /** Last folder-listing failure, shown inline under the browser. */
  folderError: string | null;
  syncState: GDriveSyncState;
  isSaving: boolean;
  isAuthorizing: boolean;
  isBrowsing: boolean;
  isSyncing: boolean;
  isDirty: boolean;
  /** Localized failure of the last sync run; empty unless that run failed. */
  syncError: string;
  message: SettingsMessageState | null;
  setClientId: (value: string) => void;
  setClientSecret: (value: string) => void;
  removeStoredSecret: () => Promise<void>;
  saveCredentials: () => Promise<void>;
  authorize: () => Promise<void>;
  disconnect: () => Promise<void>;
  enterFolder: (folder: GDriveFolderItem) => Promise<void>;
  goToParent: () => Promise<void>;
  refreshFolders: () => Promise<void>;
  selectCurrentFolder: () => Promise<void>;
  syncNow: () => Promise<void>;
}

function messageForError(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export function useGDriveSettings(load = true): UseGDriveSettingsResult {
  const { t } = useTranslation();
  const api = getDesktopAPI();
  const available = Boolean(api?.gdriveGetStatus);

  const [status, setStatus] = useState<GDriveStatus | null>(null);
  const [savedClientId, setSavedClientId] = useState('');
  const [clientId, setClientId] = useState('');
  const [clientSecret, setClientSecret] = useState('');
  const [folder, setFolder] = useState<{ id: string | null; name: string | null }>({ id: null, name: null });
  const [crumbs, setCrumbs] = useState<GDriveFolderCrumb[]>([ROOT_CRUMB]);
  const [folders, setFolders] = useState<GDriveFolderItem[]>([]);
  const [folderError, setFolderError] = useState<string | null>(null);
  const [syncState, setSyncState] = useState<GDriveSyncState>(() => gdriveSyncService.getState());
  const [isSaving, setIsSaving] = useState(false);
  const [isAuthorizing, setIsAuthorizing] = useState(false);
  const [isBrowsing, setIsBrowsing] = useState(false);
  const { message, show: showMessage, clear: clearMessage } = useSettingsMessage();
  const mountedRef = useRef(true);

  useEffect(() => {
    mountedRef.current = true;
    return () => { mountedRef.current = false; };
  }, []);

  useEffect(() => gdriveSyncService.subscribe(setSyncState), []);

  /** Adopts a renderer-safe status snapshot into the form fields. */
  const applyStatus = useCallback((next: GDriveStatus) => {
    if (!mountedRef.current) return;
    setStatus(next);
    setSavedClientId(next.clientId);
    setClientId(next.clientId);
    setClientSecret('');
    setFolder({ id: next.folderId, name: next.folderName });
    setCrumbs(next.folderId && next.folderId !== ROOT_CRUMB.id
      ? [ROOT_CRUMB, { id: next.folderId, name: next.folderName ?? next.folderId }]
      : [ROOT_CRUMB]);
    setFolderError(null);
    // Keep the shell's cloud-source readiness in step (view gating + connect guide).
    cloudSources.publishDriveStatus(next);
  }, []);

  /**
   * Lists one folder. A failure is reported through `folderError` and returns
   * null while the previously listed children stay on screen, so a transient
   * Drive error never looks like an empty folder.
   */
  const listFolders = useCallback(async (parentId: string): Promise<GDriveFolderItem[] | null> => {
    if (!api?.gdriveListFolders) return null;
    setIsBrowsing(true);
    if (mountedRef.current) setFolderError(null);
    try {
      const children = await api.gdriveListFolders(parentId);
      if (mountedRef.current) setFolderError(null);
      return children;
    } catch (error) {
      const message = messageForError(error);
      logger.warn('[GDriveSettings] Listing Drive folders failed:', message);
      if (mountedRef.current) setFolderError(message);
      return null;
    } finally {
      if (mountedRef.current) setIsBrowsing(false);
    }
  }, [api]);

  const loadCurrentFolder = useCallback(async (next: GDriveFolderCrumb[]): Promise<boolean> => {
    const current = next[next.length - 1] ?? ROOT_CRUMB;
    const children = await listFolders(current.id);
    if (!mountedRef.current || children === null) return false;
    setCrumbs(next);
    setFolders(children);
    return true;
  }, [listFolders]);

  // Initial status, and the folder listing only when the account is usable.
  // A signed-out panel must never call Drive: the main process would reject
  // with NOT_AUTHORIZED and log a failure the user cannot act on. A sheet that
  // is only being prewarmed (`load` false) fetches nothing and loads on demand.
  useEffect(() => {
    if (!available || !load) return;
    let cancelled = false;
    (async () => {
      try {
        const next = await gdriveSyncService.getStatus();
        if (cancelled || !next) return;
        applyStatus(next);
        if (!next.authorized) return;
        const children = await listFolders(next.folderId ?? ROOT_CRUMB.id);
        if (!cancelled && children) setFolders(children);
      } catch (error) {
        logger.warn('[GDriveSettings] Initial load failed:', error);
      }
    })();
    return () => { cancelled = true; };
  }, [applyStatus, available, listFolders, load]);

  const isDirty = clientId.trim() !== savedClientId
    || clientSecret.trim().length > 0;

  const saveCredentials = useCallback(async () => {
    if (!api?.gdriveSaveConfig) return;
    const nextClientId = clientId.trim();
    if (!nextClientId) {
      showMessage(t('settingsDialog.gdriveFillClientId'), 'error');
      return;
    }
    clearMessage();
    setIsSaving(true);
    try {
      // Only credential fields are sent; the selected folder is saved separately
      // so browsing to a sub-folder never silently moves the music root.
      const next = await api.gdriveSaveConfig({
        clientId: nextClientId,
        ...(clientSecret.trim() ? { clientSecret: clientSecret.trim() } : {}),
      });
      const credentialsChanged = savedClientId !== next.clientId
        || clientSecret.trim().length > 0
        || Boolean(status?.hasClientSecret) !== next.hasClientSecret;
      applyStatus(next);
      // The tokens and any listing in flight belong to the previous client.
      if (credentialsChanged) gdriveSyncService.cancelSync();
      // A "not configured" failure described the credentials just replaced.
      gdriveSyncService.clearError();
      showMessage(t('settingsDialog.gdriveConfigSaved'), 'success');
    } catch (error) {
      logger.warn('[GDriveSettings] Saving OAuth client failed:', error);
      showMessage(messageForError(error), 'error');
    } finally {
      setIsSaving(false);
    }
  }, [api, applyStatus, clearMessage, clientId, clientSecret, savedClientId, showMessage, status?.hasClientSecret, t]);

  const removeStoredSecret = useCallback(async () => {
    if (!api?.gdriveSaveConfig || !status?.hasClientSecret || isSaving || isAuthorizing) return;
    clearMessage();
    setIsSaving(true);
    try {
      const next = await api.gdriveSaveConfig({ clearClientSecret: true });
      gdriveSyncService.cancelSync();
      gdriveSyncService.clearError();
      // Refresh the connection status without overwriting unsaved OAuth fields.
      setStatus(next);
      setFolders([]);
      setFolderError(null);
      cloudSources.publishDriveStatus(next);
      showMessage(t('settingsDialog.gdriveSecretRemoved'), 'success');
    } catch (error) {
      logger.warn('[GDriveSettings] Removing OAuth client secret failed:', error);
      showMessage(messageForError(error), 'error');
    } finally {
      setIsSaving(false);
    }
  }, [api, clearMessage, isAuthorizing, isSaving, showMessage, status?.hasClientSecret, t]);

  const authorize = useCallback(async () => {
    if (!api?.gdriveAuthorize || !api.gdriveSaveConfig) return;
    clearMessage();
    // A sign-in replaces the credentials, so any listing running with the old
    // token loses its meaning immediately.
    gdriveSyncService.cancelSync();
    // Unsaved client edits must be stored first: the loopback flow reads them
    // from the main-process configuration, not from this form.
    if (isDirty) {
      const nextClientId = clientId.trim();
      if (!nextClientId) {
        showMessage(t('settingsDialog.gdriveFillClientId'), 'error');
        return;
      }
      try {
        const savedStatus = await api.gdriveSaveConfig({
          clientId: nextClientId,
          ...(clientSecret.trim() ? { clientSecret: clientSecret.trim() } : {}),
        });
        applyStatus(savedStatus);
      } catch (error) {
        showMessage(messageForError(error), 'error');
        return;
      }
    }
    setIsAuthorizing(true);
    try {
      const next = await api.gdriveAuthorize();
      applyStatus(next);
      showMessage(t('settingsDialog.gdriveAuthorized'), 'success');
      // The account just became usable: list the configured folder or My Drive
      // instead of leaving the browser stuck on its pre-sign-in empty state.
      if (next.authorized) {
        const children = await listFolders(next.folderId ?? ROOT_CRUMB.id);
        if (children) setFolders(children);
      }
      // A previously selected folder can be listed right away; without one the
      // old failure (e.g. "not authorized") no longer describes the account.
      if (next.folderId) void gdriveSyncService.syncNow();
      else gdriveSyncService.clearError();
    } catch (error) {
      logger.warn('[GDriveSettings] Authorization failed:', error);
      showMessage(messageForError(error), 'error');
    } finally {
      setIsAuthorizing(false);
    }
  }, [api, applyStatus, clearMessage, clientId, clientSecret, isDirty, listFolders, showMessage, t]);

  const disconnect = useCallback(async () => {
    if (!api?.gdriveDisconnect) return;
    clearMessage();
    // Stop the listing before its credentials are revoked and its results
    // become unusable.
    gdriveSyncService.cancelSync();
    try {
      const next = await api.gdriveDisconnect({ clearConfig: false });
      applyStatus(next);
      // Signed out: an old folder list would be stale and unusable, and a
      // previous "not authorized" failure no longer describes the panel.
      setFolders([]);
      setFolderError(null);
      gdriveSyncService.clearError();
      await gdriveSyncService.clearCache();
      showMessage(t('settingsDialog.gdriveDisconnected'), 'success');
    } catch (error) {
      logger.warn('[GDriveSettings] Disconnect failed:', error);
      showMessage(messageForError(error), 'error');
    }
  }, [api, applyStatus, clearMessage, showMessage, t]);

  const enterFolder = useCallback(async (next: GDriveFolderItem) => {
    if (!status?.authorized) return;
    clearMessage();
    const current = crumbs[crumbs.length - 1] ?? ROOT_CRUMB;
    if (next.id === current.id) return;
    // Failures surface inline through folderError; the current list stays put.
    await loadCurrentFolder([...crumbs, next]);
  }, [clearMessage, crumbs, loadCurrentFolder, status?.authorized]);

  const goToParent = useCallback(async () => {
    if (crumbs.length <= 1 || !status?.authorized) return;
    clearMessage();
    await loadCurrentFolder(crumbs.slice(0, -1));
  }, [clearMessage, crumbs, loadCurrentFolder, status?.authorized]);

  /** Re-reads the folder currently shown; the browser's refresh button. */
  const refreshFolders = useCallback(async () => {
    if (!status?.authorized || isBrowsing) return;
    clearMessage();
    await loadCurrentFolder(crumbs);
  }, [clearMessage, crumbs, isBrowsing, loadCurrentFolder, status?.authorized]);

  const selectCurrentFolder = useCallback(async () => {
    if (!api?.gdriveSaveConfig) return;
    const current = crumbs[crumbs.length - 1] ?? ROOT_CRUMB;
    clearMessage();
    // Pointing the library at another folder invalidates a listing of the old one.
    if (folder.id !== current.id) gdriveSyncService.cancelSync();
    try {
      const next = await api.gdriveSaveConfig({ folderId: current.id, folderName: current.name });
      // The saved folder must be the one the browser showed: an older folder or
      // a write that never reached the store would otherwise look like success.
      if (next.folderId !== current.id) {
        showMessage(t('settingsDialog.gdriveFolderSaveFailed'), 'error');
        return;
      }
      applyStatus(next);
      showMessage(t('settingsDialog.gdriveFolderSelected'), 'success');
      // Selecting the music folder is the moment a Drive library becomes useful.
      if (next.authorized) void gdriveSyncService.syncNow();
      else gdriveSyncService.clearError();
    } catch (error) {
      logger.warn('[GDriveSettings] Saving music folder failed:', error);
      showMessage(messageForError(error), 'error');
    }
  }, [api, applyStatus, clearMessage, crumbs, folder.id, showMessage, t]);

  const syncNow = useCallback(async () => {
    clearMessage();
    // The button stays disabled without a music folder; this guard keeps a
    // programmatic trigger from starting a run that can only fail.
    if (!status?.authorized) {
      showMessage(t('settingsDialog.gdriveErrorNotAuthorized'), 'error');
      return;
    }
    if (!folder.id) {
      showMessage(t('settingsDialog.gdriveSelectFolderFirst'), 'error');
      return;
    }
    const next = await gdriveSyncService.syncNow();
    // Only a finished run has something to report. `syncing` belongs to a newer
    // run, and `idle` means this one was cancelled (credentials saved or the
    // account signed out): "synced 0 files" would overwrite that outcome.
    if (next.status !== 'done') return;
    showMessage(t('settingsDialog.gdriveSyncDone', { count: next.summary?.total ?? 0 }), 'success');
  }, [clearMessage, folder.id, showMessage, status?.authorized, t]);

  const currentFolder = crumbs[crumbs.length - 1] ?? ROOT_CRUMB;

  return {
    available,
    status,
    clientId,
    clientSecret,
    hasStoredSecret: Boolean(status?.hasClientSecret),
    folderId: folder.id,
    folderName: folder.name,
    currentFolderId: currentFolder.id,
    currentFolderSelected: folder.id === currentFolder.id,
    crumbs,
    folders,
    folderError,
    syncState,
    isSaving,
    isAuthorizing,
    isBrowsing,
    isSyncing: syncState.status === 'syncing',
    isDirty,
    syncError: syncState.status === 'error' ? gdriveSyncErrorText(t, syncState) : '',
    message,
    setClientId,
    setClientSecret,
    removeStoredSecret,
    saveCredentials,
    authorize,
    disconnect,
    enterFolder,
    goToParent,
    refreshFolders,
    selectCurrentFolder,
    syncNow,
  };
}

/** Shape the settings card renders; exported so the card needs no hook import. */
export type GDriveSettingsModel = ReturnType<typeof useGDriveSettings>;

import { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { getDesktopAPI } from '@/services/desktopAdapter';
import { logger } from '@/services/logger';
import { gdriveSyncService, type GDriveSyncState } from '@/services/gdrive/gdriveSyncService';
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
  clearStoredSecret: boolean;
  folderId: string | null;
  folderName: string | null;
  crumbs: GDriveFolderCrumb[];
  folders: GDriveFolderItem[];
  syncState: GDriveSyncState;
  isSaving: boolean;
  isAuthorizing: boolean;
  isBrowsing: boolean;
  isSyncing: boolean;
  isDirty: boolean;
  message: SettingsMessageState | null;
  setClientId: (value: string) => void;
  setClientSecret: (value: string) => void;
  toggleClearStoredSecret: () => void;
  saveCredentials: () => Promise<void>;
  authorize: () => Promise<void>;
  disconnect: () => Promise<void>;
  enterFolder: (folder: GDriveFolderItem) => Promise<void>;
  goToParent: () => Promise<void>;
  selectCurrentFolder: () => Promise<void>;
  syncNow: () => Promise<void>;
}

function messageForError(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export function useGDriveSettings(): UseGDriveSettingsResult {
  const { t } = useTranslation();
  const api = getDesktopAPI();
  const available = Boolean(api?.gdriveGetStatus);

  const [status, setStatus] = useState<GDriveStatus | null>(null);
  const [savedClientId, setSavedClientId] = useState('');
  const [clientId, setClientId] = useState('');
  const [clientSecret, setClientSecret] = useState('');
  const [clearStoredSecret, setClearStoredSecret] = useState(false);
  const [folder, setFolder] = useState<{ id: string | null; name: string | null }>({ id: null, name: null });
  const [crumbs, setCrumbs] = useState<GDriveFolderCrumb[]>([ROOT_CRUMB]);
  const [folders, setFolders] = useState<GDriveFolderItem[]>([]);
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
    setClearStoredSecret(false);
    setFolder({ id: next.folderId, name: next.folderName });
    setCrumbs(next.folderId && next.folderId !== ROOT_CRUMB.id
      ? [ROOT_CRUMB, { id: next.folderId, name: next.folderName ?? next.folderId }]
      : [ROOT_CRUMB]);
  }, []);

  const listFolders = useCallback(async (parentId: string): Promise<GDriveFolderItem[]> => {
    if (!api?.gdriveListFolders) return [];
    setIsBrowsing(true);
    try {
      return await api.gdriveListFolders(parentId);
    } finally {
      if (mountedRef.current) setIsBrowsing(false);
    }
  }, [api]);

  const loadCurrentFolder = useCallback(async (next: GDriveFolderCrumb[]) => {
    const current = next[next.length - 1] ?? ROOT_CRUMB;
    const children = await listFolders(current.id);
    if (!mountedRef.current) return;
    setCrumbs(next);
    setFolders(children);
  }, [listFolders]);

  // Initial status + folder listing, and whenever the panel is reopened.
  useEffect(() => {
    if (!available) return;
    let cancelled = false;
    (async () => {
      try {
        const next = await gdriveSyncService.getStatus();
        if (cancelled || !next) return;
        applyStatus(next);
        const parentId = next.folderId ?? ROOT_CRUMB.id;
        const children = await listFolders(parentId);
        if (!cancelled) setFolders(children);
      } catch (error) {
        logger.warn('[GDriveSettings] Initial load failed:', error);
      }
    })();
    return () => { cancelled = true; };
  }, [applyStatus, available, listFolders]);

  const isDirty = clientId.trim() !== savedClientId
    || clientSecret.trim().length > 0
    || clearStoredSecret;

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
        ...(clearStoredSecret ? { clearClientSecret: true } : {}),
      });
      const credentialsChanged = savedClientId !== next.clientId
        || clientSecret.trim().length > 0
        || clearStoredSecret
        || Boolean(status?.hasClientSecret) !== next.hasClientSecret;
      applyStatus(next);
      // The tokens and any listing in flight belong to the previous client.
      if (credentialsChanged) gdriveSyncService.cancelSync();
      showMessage(t('settingsDialog.gdriveConfigSaved'), 'success');
    } catch (error) {
      logger.warn('[GDriveSettings] Saving OAuth client failed:', error);
      showMessage(messageForError(error), 'error');
    } finally {
      setIsSaving(false);
    }
  }, [api, applyStatus, clearMessage, clearStoredSecret, clientId, clientSecret, savedClientId, showMessage, status?.hasClientSecret, t]);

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
          ...(clearStoredSecret ? { clearClientSecret: true } : {}),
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
      // A previously selected folder can be listed right away.
      if (next.folderId) void gdriveSyncService.syncNow();
    } catch (error) {
      logger.warn('[GDriveSettings] Authorization failed:', error);
      showMessage(messageForError(error), 'error');
    } finally {
      setIsAuthorizing(false);
    }
  }, [api, applyStatus, clearMessage, clearStoredSecret, clientId, clientSecret, isDirty, showMessage, t]);

  const disconnect = useCallback(async () => {
    if (!api?.gdriveDisconnect) return;
    clearMessage();
    // Stop the listing before its credentials are revoked and its results
    // become unusable.
    gdriveSyncService.cancelSync();
    try {
      const next = await api.gdriveDisconnect({ clearConfig: false });
      applyStatus(next);
      await gdriveSyncService.clearCache();
      showMessage(t('settingsDialog.gdriveDisconnected'), 'success');
    } catch (error) {
      logger.warn('[GDriveSettings] Disconnect failed:', error);
      showMessage(messageForError(error), 'error');
    }
  }, [api, applyStatus, clearMessage, showMessage, t]);

  const enterFolder = useCallback(async (next: GDriveFolderItem) => {
    clearMessage();
    const current = crumbs[crumbs.length - 1] ?? ROOT_CRUMB;
    if (next.id === current.id) return;
    try {
      await loadCurrentFolder([...crumbs, next]);
    } catch (error) {
      logger.warn('[GDriveSettings] Listing folder failed:', error);
      showMessage(messageForError(error), 'error');
    }
  }, [clearMessage, crumbs, loadCurrentFolder, showMessage]);

  const goToParent = useCallback(async () => {
    if (crumbs.length <= 1) return;
    clearMessage();
    try {
      await loadCurrentFolder(crumbs.slice(0, -1));
    } catch (error) {
      logger.warn('[GDriveSettings] Listing parent folder failed:', error);
      showMessage(messageForError(error), 'error');
    }
  }, [clearMessage, crumbs, loadCurrentFolder, showMessage]);

  const selectCurrentFolder = useCallback(async () => {
    if (!api?.gdriveSaveConfig) return;
    const current = crumbs[crumbs.length - 1] ?? ROOT_CRUMB;
    clearMessage();
    // Pointing the library at another folder invalidates a listing of the old one.
    if (folder.id !== current.id) gdriveSyncService.cancelSync();
    try {
      const next = await api.gdriveSaveConfig({ folderId: current.id, folderName: current.name });
      applyStatus(next);
      showMessage(t('settingsDialog.gdriveFolderSelected'), 'success');
      // Selecting the music folder is the moment a Drive library becomes useful.
      if (next.authorized) void gdriveSyncService.syncNow();
    } catch (error) {
      logger.warn('[GDriveSettings] Saving music folder failed:', error);
      showMessage(messageForError(error), 'error');
    }
  }, [api, applyStatus, clearMessage, crumbs, folder.id, showMessage, t]);

  const syncNow = useCallback(async () => {
    clearMessage();
    const next = await gdriveSyncService.syncNow();
    // A newer run superseded this one; it owns the final message.
    if (next.status === 'syncing') return;
    if (next.status === 'error') {
      showMessage(next.message || t('settingsDialog.gdriveSyncFailed'), 'error');
      return;
    }
    showMessage(t('settingsDialog.gdriveSyncDone', { count: next.summary?.total ?? 0 }), 'success');
  }, [clearMessage, showMessage, t]);

  return {
    available,
    status,
    clientId,
    clientSecret,
    hasStoredSecret: Boolean(status?.hasClientSecret),
    clearStoredSecret,
    folderId: folder.id,
    folderName: folder.name,
    crumbs,
    folders,
    syncState,
    isSaving,
    isAuthorizing,
    isBrowsing,
    isSyncing: syncState.status === 'syncing',
    isDirty,
    message,
    setClientId,
    setClientSecret,
    toggleClearStoredSecret: () => setClearStoredSecret(previous => !previous),
    saveCredentials,
    authorize,
    disconnect,
    enterFolder,
    goToParent,
    selectCurrentFolder,
    syncNow,
  };
}

/** Shape the settings card renders; exported so the card needs no hook import. */
export type GDriveSettingsModel = ReturnType<typeof useGDriveSettings>;

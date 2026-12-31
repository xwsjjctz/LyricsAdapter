import { useEffect, useRef, useState } from 'react';
import type { SlotId, Track } from '../types';
import { logger } from '../services/logger';
import { registerCommand } from '../services/debugCommands';
import { gdriveSyncService, type GDriveSyncState } from '../services/gdrive/gdriveSyncService';

interface UseGoogleDriveSyncOptions {
  /** The slot the library view is showing; Drive syncs lazily on first view. */
  dataSource: SlotId;
  /** Writes Drive membership into the cloud slot (never touches WebDAV rows). */
  onReplaceGDriveTracks: (tracks: Track[]) => void;
}

/**
 * Wires the Google Drive library into the cloud slot.
 *
 * The composition root registers the slot writer here and triggers the first
 * sync when the cloud slot is first shown, mirroring the WebDAV auto-load.
 * Restored tracks come from `useLibraryLoad`, so an offline start still lists
 * the library; the sync only refreshes membership and metadata.
 *
 * Returns the live sync state so the caller can surface progress.
 */
export function useGoogleDriveSync({ dataSource, onReplaceGDriveTracks }: UseGoogleDriveSyncOptions): GDriveSyncState {
  const applierRef = useRef(onReplaceGDriveTracks);
  applierRef.current = onReplaceGDriveTracks;
  const [syncState, setSyncState] = useState<GDriveSyncState>(() => gdriveSyncService.getState());

  useEffect(() => {
    gdriveSyncService.setApplier(tracks => applierRef.current(tracks));
    return () => gdriveSyncService.setApplier(null);
  }, []);

  useEffect(() => gdriveSyncService.subscribe(setSyncState), []);

  const syncAttemptedRef = useRef(false);
  useEffect(() => {
    if (dataSource !== 'cloud' || syncAttemptedRef.current) return;
    syncAttemptedRef.current = true;
    void gdriveSyncService.syncIfConfigured().catch(error => {
      logger.warn('[GDriveSync] Auto sync failed:', error);
    });
  }, [dataSource]);

  // Console helpers for debugging a Drive library without the settings panel.
  useEffect(() => {
    const unregisterSync = registerCommand(
      'sync_gdrive',
      () => { void gdriveSyncService.syncNow(); },
      'Sync the Google Drive music folder into the cloud slot',
    );
    const unregisterClear = registerCommand(
      'clear_gdrive_cache',
      () => { void gdriveSyncService.clearCache(); },
      'Clear cached Google Drive metadata and listing snapshot',
    );
    return () => {
      unregisterSync();
      unregisterClear();
    };
  }, []);

  return syncState;
}

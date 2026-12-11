import { app } from 'electron';
import { fork, ChildProcess } from 'child_process';
import path from 'path';
import { logger } from '../logger';
import { handleIpc } from './ipcMainTyped';

let cleanupProcess: ChildProcess | null = null;

/** Windows caps a process command line near 32k chars; keep the payload small. */
const MAX_CLEANUP_ARGV_CHARS = 20_000;

function sanitizeIds(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((id): id is string => typeof id === 'string' && id.length > 0) : [];
}

export function registerCleanupHandlers(): void {
  handleIpc('run-startup-cleanup', async (_event, activeTrackIds: string[], activeCoverIds?: string[]) => {
    if (cleanupProcess) {
      logger.debug('[Cleanup] Cleanup already running, skipping');
      return { success: true, message: 'already_running' };
    }

    const userDataPath = app.getPath('userData');
    const appPath = app.getAppPath();
    const cleanupScriptPath = path.join(appPath, 'dist-electron', 'cleanup.js');

    // The track ids alone already protect provider covers whose hash drifted
    // (cleanup matches Drive file ids by suffix); cover ids are extra insurance
    // and are dropped first if they would overflow the command line.
    const trackIds = sanitizeIds(activeTrackIds);
    const coverIds = sanitizeIds(activeCoverIds);
    const coverArg = JSON.stringify(coverIds);
    const trackArg = JSON.stringify(trackIds);
    const useCoverIds = coverArg.length + trackArg.length <= MAX_CLEANUP_ARGV_CHARS;
    const args = [
      userDataPath,
      trackArg,
      useCoverIds ? coverArg : '[]',
    ];

    logger.info('[Cleanup] Starting cleanup process...');

    return new Promise((resolve) => {
      try {
        cleanupProcess = fork(cleanupScriptPath, args, {
          detached: true,
          stdio: 'ignore',
          // A fork inherits the parent's Node flags by default. Exclude
          // inspector flags so Electron main and cleanup never contend for
          // the same debugging port.
          execArgv: process.execArgv.filter((arg) => !arg.startsWith('--inspect')),
        });

        cleanupProcess.on('error', (err) => {
          logger.error('[Cleanup] Process error:', err);
          cleanupProcess = null;
          resolve({ success: false, error: err.message });
        });

        cleanupProcess.on('exit', (code) => {
          logger.info(`[Cleanup] Process exited with code ${code}`);
          cleanupProcess = null;
          resolve({ success: true, exitCode: code });
        });

        cleanupProcess.unref();
        logger.info('[Cleanup] Cleanup process spawned');
      } catch (err) {
        logger.error('[Cleanup] Failed to spawn cleanup process:', err);
        cleanupProcess = null;
        resolve({ success: false, error: (err as Error).message });
      }
    });
  });
}

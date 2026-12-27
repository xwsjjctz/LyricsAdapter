// SPDX-License-Identifier: GPL-3.0-only
import { app, dialog } from 'electron';
import { spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync, backup } from 'node:sqlite';
import { setTimeout as delay } from 'node:timers/promises';
import { comparePluginVersions } from '../../src/shared/pluginUpdate';
import { logger } from '../logger';
import { collectNativeAccountsFromSource, enablePreviouslyTrusted } from './nativeMigration';

interface Manifest { version: string; setup: string; files: Record<string, string> }

function verify(file: string, expected: string): void {
  const stat = fs.lstatSync(file);
  if (!stat.isFile() || createHash('sha256').update(fs.readFileSync(file)).digest('hex') !== expected)
    throw new Error('Unexpected native file');
}

async function copy(source: string, target: string, skipDatabase = false): Promise<void> {
  if (!(await fs.promises.lstat(source)).isDirectory()) throw new Error('Linked directory');
  await fs.promises.mkdir(target);
  for (const name of await fs.promises.readdir(source)) {
    if (skipDatabase && /^state\.sqlite3(?:$|-(?:wal|shm|journal)$)/.test(name)) continue;
    const from = path.join(source, name), to = path.join(target, name);
    const stat = await fs.promises.lstat(from);
    if (stat.isDirectory()) await copy(from, to);
    else if (stat.isFile() && stat.nlink === 1) await fs.promises.copyFile(from, to, fs.constants.COPYFILE_EXCL);
    else throw new Error('Linked or unsupported file');
  }
}

async function snapshot(source: string, folder: string): Promise<string> {
  fs.mkdirSync(path.dirname(folder), { recursive: true });
  fs.mkdirSync(folder);
  const target = path.join(folder, 'Electron');
  await copy(source, target, true);
  const db = new DatabaseSync(path.join(source, 'state.sqlite3'), { readOnly: true });
  try {
    await backup(db, path.join(target, 'state.sqlite3'));
  } finally { db.close(); }
  const cache = path.join(folder, 'lyrics-adapter');
  fs.mkdirSync(cache);
  const data = app.getPath('userData');
  for (const name of ['library-index.json', 'covers']) {
    const file = path.join(data, name);
    if (!fs.existsSync(file)) continue;
    if (name === 'covers') await copy(file, path.join(cache, name));
    else if (fs.lstatSync(file).isFile()) await fs.promises.copyFile(file, path.join(cache, name));
  }
  return target;
}

export function runTransitionStep(exe: string, args: string[], payload?: Buffer): Promise<void> {
  return new Promise((resolve, reject) => {
    const child = spawn(exe, args, { windowsHide: true, stdio: ['pipe', 'ignore', 'ignore'], cwd: path.dirname(exe) });
    // Wait for close even after a pipe error. The importer may still own the
    // profile lock. Its directory swap has a recovery journal for hard stops.
    let pipeFailed = false;
    const timeout = setTimeout(() => {
      child.kill();
      reject(new Error('Native step timed out'));
    }, payload ? 10 * 60_000 : 5 * 60_000);
    child.once('error', () => {
      clearTimeout(timeout);
      reject(new Error('Native process unavailable'));
    });
    child.stdin.once('error', () => { pipeFailed = true; });
    child.once('close', code => {
      clearTimeout(timeout);
      if (!pipeFailed && code === 0) resolve();
      else reject(new Error('Native process failed'));
    });
    child.stdin.end(payload);
  });
}

function installedVersion(current: string): string | undefined {
  if (!fs.existsSync(current)) return undefined;
  const xml = fs.readFileSync(path.join(current, 'sq.version'), 'utf8');
  const version = /<version>([^<]+)<\/version>/.exec(xml)?.[1];
  if (!xml.includes('<id>LyricsAdapter.Desktop</id>') || !version) throw new Error('Unknown installation');
  return version;
}

async function launch(exe: string, profile: string, retries: number): Promise<void> {
  const token = randomUUID().replaceAll('-', '');
  const ready = path.join(profile, 'ready-' + token);
  const child = spawn(exe, ['--handoff', token], { detached: true, stdio: 'ignore', cwd: path.dirname(exe) });
  let exited = false;
  let status: string | number = 'unknown';
  child.on('error', (error: NodeJS.ErrnoException) => { exited = true; status = error.code ?? 'spawn'; });
  child.on('exit', code => { exited = true; status = code ?? 'signal'; });
  child.unref();
  for (let i = 0; i < 300; i++) {
    await delay(100);
    // A second launch exits as soon as the original window acknowledges it.
    // Do not lose that receipt when the process exits before our first poll.
    if (fs.existsSync(ready)) {
      try { fs.unlinkSync(ready); } catch { /* Cleanup cannot invalidate a successful launch. */ }
      return;
    }
    if (exited) {
      logger.warn('[WindowsTransition] Native player exited before handoff', { status, retries });
      // During a Velopack swap the new sq.version may already be readable
      // while the app host is still unavailable. Retry only a child that
      // actually exited, never a slow player that may be writing its library.
      if (!retries) break;
      await delay(1000);
      return launch(exe, profile, retries - 1);
    }
  }
  // Only stop the unacknowledged child we just started, never an existing player.
  if (!exited) child.kill();
  throw new Error('Native window unavailable');
}

export type TransitionPhase = 'backup' | 'accounts' | 'install' | 'verify' | 'import' | 'launch';

function verifyInstallation(current: string, manifest: Manifest): void {
  for (const [name, hash] of Object.entries(manifest.files)) verify(path.join(current, name), hash);
}

// Called before the first window, updater and plugin services. The old executable
// remains a launcher and an explicit --electron rollback entry point.
export async function transitionToWindows(source: string, initializeLegacy: () => void,
  progress?: (phase: TransitionPhase) => Promise<void>): Promise<boolean> {
  if (!app.isPackaged || process.platform !== 'win32' || process.arch !== 'x64' || process.argv.includes('--electron'))
    return false;
  // Match the native TargetPlatformMinVersion. Older systems keep Electron.
  const [major = 0, , build = 0] = os.release().split('.').map(Number);
  if (!(major > 10 || (major === 10 && build >= 19041))) return false;
  const bundle = path.join(process.resourcesPath, 'transition');
  const local = process.env['LOCALAPPDATA'];
  if (!local || !fs.existsSync(bundle)) return false;
  const current = path.join(local, 'LyricsAdapter.Desktop', 'current');
  const profile = path.join(local, 'LyricsAdapter.WinUI3');
  const exe = path.join(current, 'LyricsAdapter.exe');
  const marker = path.join(profile, 'electron-v1.json');
  const en = !app.getLocale().startsWith('zh');
  let phase = 'preflight';
  try {
    const manifest: Manifest = JSON.parse(fs.readFileSync(path.join(bundle, 'manifest.json'), 'utf8'));
    if (manifest.version !== app.getVersion() || !manifest.files['LyricsAdapter.exe'] ||
        !manifest.files['LyricsAdapter.Core.dll']) throw new Error('Incomplete or mismatched native bundle');
    const migrated = fs.existsSync(marker);
    if (migrated) {
      // The current directory briefly disappears between rename operations.
      // A permanent uninstall still returns to Electron without reinstalling.
      for (let i = 0; i < 20 && !fs.existsSync(exe); i++) {
        if (!fs.existsSync(path.join(local, 'LyricsAdapter.Desktop', 'Update.exe'))) break;
        await delay(100);
      }
    }
    const version = installedVersion(current);
    if (!migrated) {
      if (version && comparePluginVersions(version, manifest.version) > 0) throw new Error('Newer version installed');
      // A running Windows executable cannot be opened for writing. Do not let
      // Setup replace a running instance or force it to close.
      if (version) fs.closeSync(fs.openSync(exe, 'r+'));
      const setup = path.join(bundle, 'Setup.exe');
      verify(setup, manifest.setup);
      phase = 'backup';
      await progress?.('backup');
      if (!fs.existsSync(path.join(source, 'state.sqlite3'))) initializeLegacy();
      const id = randomUUID().replaceAll('-', '');
      const saved = await snapshot(source, path.join(local, 'LyricsAdapter.Backups', 'transition-' + id));
      phase = 'accounts';
      await progress?.('accounts');
      const accounts = collectNativeAccountsFromSource(saved);
      const enabled = accounts.plugins.filter(p => p.wasEnabled);
      if (enabled.length) {
        const choice = await dialog.showMessageBox({
          type: 'question', title: 'LyricsAdapter',
          message: en ? 'Keep these plugins enabled in the native app?' : '在原生版中继续启用以下插件？',
          detail: enabled.map(p => p.id + ' · ' + p.version).join('\n') + '\n\n' +
            (en ? 'Only enable code you trust. Settings and sign-ins will be copied either way.'
                : '请仅启用你信任的代码。两种选项都会迁移配置和登录信息。'),
          buttons: en ? ['Import disabled', 'Keep enabled'] : ['导入并停用', '继续启用'],
          defaultId: 0, cancelId: 0,
        });
        if (choice.response === 1) enablePreviouslyTrusted(accounts);
      }
      phase = 'install';
      await progress?.('install');
      let needsSetup = version !== manifest.version;
      if (!needsSetup) {
        // A locally installed preview can have the release version but different bits.
        try { verifyInstallation(current, manifest); } catch { needsSetup = true; }
      }
      if (needsSetup) await runTransitionStep(setup, ['--silent']);
      if (installedVersion(current) !== manifest.version) throw new Error('Setup did not complete');
      phase = 'verify';
      await progress?.('verify');
      verifyInstallation(current, manifest);
      phase = 'import';
      await progress?.('import');
      const payload = Buffer.from(JSON.stringify({ version: 1, id, accounts }));
      try {
        if (payload.length > 128 * 1024 * 1024) throw new Error('Migration too large');
        await runTransitionStep(exe, ['--migrate-electron'], payload);
      } finally { payload.fill(0); }
      const result = JSON.parse(fs.readFileSync(marker, 'utf8'));
      if (result.backup !== id) throw new Error('Unexpected backup');
      if (result.skipped) await dialog.showMessageBox({
        type: 'info', title: 'LyricsAdapter',
        message: en ? 'Some accounts or plugins were kept separately.' : '部分账户或插件已单独保留。',
        detail: en ? 'Existing native accounts take priority. The original profile and its backup are intact.'
          : '原生版已有账户优先。未关联的凭据已单独保存，原始数据和备份均已保留。',
      });
    } else {
      if (!version) return false; // Respect a later native uninstall.
      // An older shortcut must not reinstall over a newer Velopack update.
      // Only redirect after the native importer has committed a valid receipt.
      const receipt = JSON.parse(fs.readFileSync(marker, 'utf8'));
      if (receipt.version !== 1 || typeof receipt.backup !== 'string' || !/^[a-f0-9]{32}$/.test(receipt.backup))
        throw new Error('Invalid migration receipt');
    }
    phase = 'launch';
    await progress?.('launch');
    await launch(exe, profile, migrated ? 2 : 0);
    return true;
  } catch {
    logger.warn('[WindowsTransition] Falling back to Electron', { phase });
    await dialog.showMessageBox({
      type: 'warning', title: 'LyricsAdapter',
      message: en ? 'Could not switch to the native app. Opening Electron.' : '未能切换到原生版，本次继续使用 Electron。',
      detail: (en ? 'Your original data is retained. Close the native app before retrying. Step: '
        : '原始数据已保留。请先退出已运行的原生版再重试。失败阶段为 ') + phase,
    });
    return false;
  }
}

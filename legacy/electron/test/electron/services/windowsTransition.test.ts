// @vitest-environment node
import { createHash } from 'node:crypto';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { runTransitionStep, transitionToWindows } from '../../../electron/services/windowsTransition';

const mocks = vi.hoisted(() => ({ spawn: vi.fn(), dialog: vi.fn(), collect: vi.fn(() => ({ plugins: [] })) }));
vi.mock('electron', () => ({
  app: { isPackaged: true, getVersion: () => '0.8.0', getLocale: () => 'zh', getPath: () => root },
  dialog: { showMessageBox: mocks.dialog },
}));
vi.mock('node:child_process', () => ({ spawn: mocks.spawn }));
vi.mock('../../../electron/logger', () => ({ logger: { warn: vi.fn() } }));
vi.mock('../../../electron/services/nativeMigration', () => ({ collectNativeAccountsFromSource: mocks.collect }));

let root: string, source: string, bundle: string, profile: string, current: string;
const digest = (text: string) => createHash('sha256').update(text).digest('hex');
const files = ['LyricsAdapter.exe', 'LyricsAdapter.Core.dll'];
const initialize = vi.fn();

function install(version: string) {
  fs.mkdirSync(current, { recursive: true });
  fs.writeFileSync(path.join(current, 'sq.version'), `<id>LyricsAdapter.Desktop</id><version>${version}</version>`);
  for (const name of files) fs.writeFileSync(path.join(current, name), name);
}

beforeEach(() => {
  root = fs.mkdtempSync(path.join(os.tmpdir(), 'la-transition-'));
  bundle = path.join(root, 'transition');
  source = path.join(root, 'source');
  current = path.join(root, 'LyricsAdapter.Desktop', 'current');
  profile = path.join(root, 'LyricsAdapter.WinUI3');
  for (const folder of [source, bundle, profile]) fs.mkdirSync(folder);
  const db = new DatabaseSync(path.join(source, 'state.sqlite3'));
  db.exec('CREATE TABLE fixture(id INTEGER PRIMARY KEY)');
  db.close();
  fs.writeFileSync(path.join(bundle, 'Setup.exe'), 'setup');
  fs.writeFileSync(path.join(bundle, 'manifest.json'), JSON.stringify({
    version: '0.8.0', setup: digest('setup'), files: Object.fromEntries(files.map(n => [n, digest(n)])),
  }));
  vi.spyOn(os, 'release').mockReturnValue('10.0.22631');
  vi.stubEnv('LOCALAPPDATA', root);
  vi.stubGlobal('process', Object.create(process, {
    arch: { value: 'x64' }, platform: { value: 'win32' }, resourcesPath: { value: root }, argv: { value: [] },
  }));
  mocks.spawn.mockImplementation((_exe: string, args: string[]) => {
    const child = new EventEmitter();
    const stdin = Object.assign(new EventEmitter(), {
      end(data?: Buffer) {
        if (args[0] === '--silent') install('0.8.0');
        if (args[0] === '--migrate-electron') {
          const { id } = JSON.parse(data!.toString());
          fs.writeFileSync(path.join(profile, 'electron-v1.json'), JSON.stringify({ version: 1, backup: id }));
        }
        queueMicrotask(() => child.emit('close', 0));
      },
    });
    if (args[0] === '--handoff') {
      fs.writeFileSync(path.join(profile, 'ready-' + args[1]), 'ready');
      queueMicrotask(() => child.emit('exit', 0));
    }
    return Object.assign(child, { stdin, unref() {} });
  });
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  vi.clearAllMocks();
  fs.rmSync(root, { recursive: true, force: true });
});

it('backs up before setup, imports once and lets a newer native player own subsequent launches', async () => {
  const progress = vi.fn(async () => {});
  expect(await transitionToWindows(source, initialize, progress)).toBe(true);
  expect(progress.mock.calls.flat()).toEqual(['backup', 'accounts', 'install', 'verify', 'import', 'launch']);
  expect(mocks.collect.mock.invocationCallOrder[0]).toBeLessThan(mocks.spawn.mock.invocationCallOrder[0]!);
  const receipt = JSON.parse(fs.readFileSync(path.join(profile, 'electron-v1.json'), 'utf8'));
  const backup = path.join(root, 'LyricsAdapter.Backups', 'transition-' + receipt.backup, 'Electron', 'state.sqlite3');
  expect(fs.existsSync(backup)).toBe(true);
  install('0.9.0');
  expect(await transitionToWindows(source, initialize)).toBe(true);
  expect(mocks.spawn.mock.calls.map(call => call[1][0])).toEqual(['--silent', '--migrate-electron', '--handoff', '--handoff']);
  expect(mocks.collect).toHaveBeenCalledTimes(1);
  expect(mocks.dialog).not.toHaveBeenCalled();
  expect(fs.readdirSync(profile)).toEqual(['electron-v1.json']);
  expect(initialize).not.toHaveBeenCalled();
});

it('repairs a mismatched preview before importing and never downgrades a newer install', async () => {
  install('0.8.1');
  expect(await transitionToWindows(source, initialize)).toBe(false);
  expect(mocks.spawn).not.toHaveBeenCalled();
  install('0.8.0');
  fs.appendFileSync(path.join(current, files[1]!), 'preview');
  expect(await transitionToWindows(source, initialize)).toBe(true);
  expect(mocks.spawn.mock.calls.map(c => c[1][0])).toEqual(['--silent', '--migrate-electron', '--handoff']);
});

it.each(['--silent', '--migrate-electron'])('bounds a stalled %s child', async arg => {
  vi.useFakeTimers();
  const kill = vi.fn();
  mocks.spawn.mockReturnValueOnce(Object.assign(new EventEmitter(), {
    stdin: Object.assign(new EventEmitter(), { end() {} }), kill,
  }));
  const step = runTransitionStep('fixture.exe', [arg], arg === '--silent' ? undefined : Buffer.from('{}'));
  const failed = expect(step).rejects.toThrow('timed out');
  await vi.advanceTimersByTimeAsync(600_000);
  await failed;
  expect(kill).toHaveBeenCalledOnce();
  expect(vi.getTimerCount()).toBe(0);
});

it('keeps the snapshot and offers Electron on import failure, then retries cleanly', async () => {
  install('0.8.0');
  mocks.spawn.mockImplementationOnce(() => {
    const child = new EventEmitter();
    queueMicrotask(() => child.emit('close', 20));
    return Object.assign(child, { stdin: Object.assign(new EventEmitter(), { end() {} }) });
  });
  const db = path.join(source, 'state.sqlite3');
  const before = fs.readFileSync(db);
  expect(await transitionToWindows(source, initialize)).toBe(false);
  expect(fs.readFileSync(db)).toEqual(before);
  expect(fs.existsSync(path.join(profile, 'electron-v1.json'))).toBe(false);
  expect(fs.readdirSync(path.join(root, 'LyricsAdapter.Backups'))).toHaveLength(1);
  expect(mocks.dialog).toHaveBeenCalledOnce();
  expect(await transitionToWindows(source, initialize)).toBe(true);
  expect(fs.readdirSync(path.join(root, 'LyricsAdapter.Backups'))).toHaveLength(2);
});

it('keeps the original player on unsupported Windows or an explicit rollback', async () => {
  vi.mocked(os.release).mockReturnValue('10.0.18363');
  expect(await transitionToWindows(source, initialize)).toBe(false);
  vi.mocked(os.release).mockReturnValue('10.0.19045');
  process.argv.push('--electron');
  expect(await transitionToWindows(source, initialize)).toBe(false);
  expect(mocks.spawn).not.toHaveBeenCalled();
  expect(mocks.collect).not.toHaveBeenCalled();
});

it('waits out a Velopack swap and retries an early exit without rerunning migration', async () => {
  install('0.8.1');
  const folder = path.dirname(current);
  fs.writeFileSync(path.join(folder, 'Update.exe'), '');
  fs.writeFileSync(path.join(profile, 'electron-v1.json'), JSON.stringify({ version: 1, backup: 'a'.repeat(32) }));
  fs.renameSync(current, current + '.new');
  mocks.spawn.mockImplementationOnce(() => {
    const child = Object.assign(new EventEmitter(), { unref() {} });
    queueMicrotask(() => child.emit('exit', 1));
    return child;
  });
  setTimeout(() => fs.renameSync(current + '.new', current), 50);
  expect(await transitionToWindows(source, initialize)).toBe(true);
  expect(mocks.spawn.mock.calls.map(c => c[1][0])).toEqual(['--handoff', '--handoff']);
  expect(mocks.collect).not.toHaveBeenCalled();
  expect(mocks.dialog).not.toHaveBeenCalled();
});

it('rejects a damaged installer before copying any account data', async () => {
  fs.appendFileSync(path.join(bundle, 'Setup.exe'), 'corrupt');
  expect(await transitionToWindows(source, initialize)).toBe(false);
  expect(mocks.dialog).toHaveBeenCalledOnce();
  expect(mocks.spawn).not.toHaveBeenCalled();
  expect(mocks.collect).not.toHaveBeenCalled();
});

// SPDX-License-Identifier: GPL-3.0-only
// Entry point of the optional, signed migration app. Never loaded by the player.
import { app } from 'electron';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { collectMacAccountsFromSource } from './services/nativeMigration';

async function migrate(): Promise<void> {
  // A standalone launch, terminal or unrelated app must never receive account data.
  const trusted = require(path.join(process.resourcesPath, 'parent.node')) as boolean;
  const verify = process.argv.includes('--verify-handoff');
  const read = process.argv.includes('--import-accounts');
  if (trusted !== true || !fs.fstatSync(1).isFIFO() || verify === read) throw new Error('Invalid recipient');
  await app.whenReady();
  // CI exercises the real signed parent/child pipe without opening any user profile.
  const accounts = verify
    ? { version: 1, skipped: 0, cloud: [], plugins: [] }
    : collectMacAccountsFromSource(path.join(os.homedir(), '.la'));
  const bytes = Buffer.from(JSON.stringify(accounts));
  try {
    if (bytes.length > 128 * 1024 * 1024) throw new Error('Account data too large');
    for (let offset = 0; offset < bytes.length;) {
      const count = fs.writeSync(1, bytes, offset, bytes.length - offset);
      if (!count) throw new Error('Incomplete migration');
      offset += count;
    }
  } finally {
    bytes.fill(0);
  }
}

// Keep the original product name for Electron's macOS safeStorage service.
app.setName('LyricsAdapter');
app.dock?.hide();
void migrate().then(() => app.exit(0), () => app.exit(1));

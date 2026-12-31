// SPDX-License-Identifier: GPL-3.0-only
// A separate, notarized Electron fallback. No update feed: a recovered
// installation must not start the same failing transition on next quit.
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
const { build, Platform, Arch } = require('electron-builder');
const { version } = require('../../package.json');

async function main() {
  const output = path.resolve(process.argv[2] || 'release');
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'la-mac-recovery-'));
  try {
    await build({
      targets: Platform.MAC.createTarget(['dir'], Arch.arm64),
      publish: 'never',
      config: {
        directories: { output: scratch },
        publish: null,
        mac: { electronLanguages: ['en-US', 'zh-CN'], extendInfo: { LAElectronRecovery: true } },
      },
    });
    const app = path.join(scratch, 'mac-arm64/LyricsAdapter.app');
    if (fs.existsSync(path.join(app, 'Contents/Resources/app-update.yml'))) {
      throw new Error('Recovery build unexpectedly enables automatic updates');
    }
    fs.mkdirSync(output, { recursive: true });
    const name = `LyricsAdapter-Recovery-${version}-mac-arm64.zip`;
    execFileSync('/usr/bin/ditto', ['-c', '-k', '--keepParent', app, path.join(scratch, name)]);
    fs.copyFileSync(path.join(scratch, name), path.join(output, name));
  } finally {
    fs.rmSync(scratch, { recursive: true, force: true });
  }
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });

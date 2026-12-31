// SPDX-License-Identifier: GPL-3.0-only
// Keep the Electron runtime out of the SwiftUI player and Sparkle downloads.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { build, Platform, Arch } = require('electron-builder');
const { version } = require('../../package.json');

async function main() {
  const local = process.argv[2] === '--local';
  const output = local ? fs.mkdtempSync(path.join(os.tmpdir(), 'la-migration-adhoc-')) : path.resolve(__dirname, '../../release');
  const root = path.resolve(__dirname, '../..');
  const projectDir = fs.mkdtempSync(path.join(os.tmpdir(), 'la-migration-'));
  try {
    fs.writeFileSync(path.join(projectDir, 'package.json'), JSON.stringify({
      name: 'lyrics-adapter-migration', version, main: 'main.cjs', author: 'xwsjjctz',
      description: 'LyricsAdapter macOS account migration',
    }));
    require('esbuild').buildSync({
      entryPoints: [path.join(root, 'legacy/electron/electron/macMigration.ts')], platform: 'node', bundle: true,
      banner: { js: "const moduleURL = require('node:url').pathToFileURL(__filename).href;" },
      define: { 'import.meta.url': 'moduleURL' }, external: ['electron'], outfile: path.join(projectDir, 'main.cjs'),
    });
    const addon = path.join(projectDir, 'parent.node');
    execFileSync('xcrun', ['clang', '-arch', 'arm64', '-mmacosx-version-min=15.0', '-fobjc-arc',
      '-bundle', '-undefined', 'dynamic_lookup', '-framework', 'Foundation', '-framework', 'Security',
      '-I', path.resolve(process.execPath, '../../include/node'),
      path.join(root, 'swiftui/Packaging/Migration/Parent.m'), '-o', addon], { stdio: 'inherit' });
    await build({
      projectDir, targets: Platform.MAC.createTarget(['zip'], Arch.arm64), publish: 'never',
      config: {
        appId: 'com.lyricsadapter.app.migration', productName: 'LyricsAdapter',
        electronVersion: require('electron/package.json').version,
        ...(local ? { electronDist: path.join(root, 'node_modules/electron/dist') } : {}),
        directories: { output: path.join(projectDir, 'output') },
        files: ['main.cjs'], extraResources: [{ from: addon, to: 'parent.node' }],
        icon: path.join(root, 'assets/app-icon/icon.png'), npmRebuild: false,
        afterSign: require('../release/verifyMacRelease.cjs'),
        mac: {
          artifactName: 'LyricsAdapter-Migration-${version}-mac-arm64.zip',
          // Keep only the player's languages. The headless helper doesn't need
          // hundreds of Chromium locale packs individually signed and timestamped.
          electronLanguages: ['en-US', 'zh-CN'],
          forceCodeSigning: !local, hardenedRuntime: !local, notarize: !local,
          ...(local ? { identity: '-' } : {}),
          extendInfo: { LSUIElement: true },
        },
      },
    });
    const archive = `LyricsAdapter-Migration-${version}-mac-arm64.zip`;
    fs.mkdirSync(output, { recursive: true });
    fs.copyFileSync(path.join(projectDir, 'output', archive), path.join(output, archive));
    console.log(path.join(output, archive));
  } finally {
    fs.rmSync(projectDir, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });

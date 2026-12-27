// SPDX-License-Identifier: GPL-3.0-only
// Run once as the dedicated macOS signing user. GitHub's own config.sh
// prompts for the short-lived runner registration token.
'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { execFileSync } = require('node:child_process');
const { pipeline } = require('node:stream/promises');
const { repository } = require('./macReleaseManifest.cjs');

async function setup() {
  if (process.platform !== 'darwin' || process.arch !== 'arm64' || !process.getuid() || process.env.GITHUB_ACTIONS) {
    throw new Error('Run interactively on an Apple Silicon Mac as the signing user, without sudo.');
  }
  process.chdir(path.resolve(__dirname, '..'));
  const version = fs.readFileSync('.nvmrc', 'utf8').trim();
  if (process.versions.node !== version) throw new Error('Select arm64 Node ' + version + ' first.');
  const base = path.join(os.homedir(), '.lyricsadapter-signing');
  const runner = path.join(base, 'runner');
  const hook = path.join(base, 'guard.sh');
  if (fs.existsSync(base)) throw new Error('Existing setup, refusing to overwrite ' + base);
  const run = (program, args, cwd) => execFileSync(program, args, { cwd, stdio: 'inherit' });
  run('/usr/bin/xcodebuild', ['-version']);
  run(process.execPath, ['scripts/checkMacRelease.cjs']);
  const api = await fetch('https://api.github.com/repos/actions/runner/releases/latest');
  if (!api.ok) throw new Error('Cannot look up GitHub Actions runner: ' + api.status);
  const release = await api.json();
  const asset = release.assets.find(a => /^actions-runner-osx-arm64-[\d.]+\.tar\.gz$/.test(a.name));
  if (!asset || !/^sha256:[0-9a-f]{64}$/.test(asset.digest) ||
      asset.browser_download_url !== `https://github.com/actions/runner/releases/download/${release.tag_name}/${asset.name}`) {
    throw new Error('Missing official GitHub Actions arm64 package or checksum.');
  }
  process.umask(0o077);
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'la-runner-'));
  try {
    const archive = path.join(tmp, asset.name);
    const response = await fetch(asset.browser_download_url);
    if (!response.ok) throw new Error('Cannot download GitHub Actions runner: ' + response.status);
    const hash = createHash('sha256');
    await pipeline(response.body, async function* (stream) {
      for await (const chunk of stream) { hash.update(chunk); yield chunk; }
    }, fs.createWriteStream(archive, { flags: 'wx' }));
    if ('sha256:' + hash.digest('hex') !== asset.digest) throw new Error('Runner checksum mismatch.');
    fs.mkdirSync(base);
    fs.mkdirSync(runner);
    run('/usr/bin/tar', ['-xzf', archive], runner);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  fs.copyFileSync('scripts/macRunnerGuard.sh', hook, fs.constants.COPYFILE_EXCL);
  fs.chmodSync(hook, 0o500);
  console.log(`Get a registration token from https://github.com/${repository}/settings/actions/runners/new`);
  run('./config.sh', ['--url', 'https://github.com/' + repository, '--name', 'lyricsadapter-signing-mac',
    '--labels', 'lyricsadapter-signing', '--work', '_work'], runner);
  const env = ['ACTIONS_RUNNER_HOOK_JOB_STARTED=' + hook];
  for (const name of ['APPLE_KEYCHAIN_PROFILE', 'APPLE_KEYCHAIN', 'SPARKLE_KEYCHAIN_ACCOUNT', 'CSC_NAME']) {
    const value = process.env[name];
    if (value && !/[\r\n]/.test(value)) env.push(name + '=' + value);
  }
  fs.appendFileSync(path.join(runner, '.env'), '\n' + env.join('\n') + '\n');
  run('./svc.sh', ['install'], runner);
  run('./svc.sh', ['start'], runner);
  console.log('Signing runner service started. Check its status in GitHub Actions.');
}

if (require.main === module) setup().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});

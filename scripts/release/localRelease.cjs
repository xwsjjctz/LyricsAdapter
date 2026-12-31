// SPDX-License-Identifier: GPL-3.0-only
'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { isDeepStrictEqual } = require('node:util');
const { spawn, execFileSync } = require('node:child_process');
const { pipeline } = require('node:stream/promises');
const { repository, tag, names, manifestName, manifest, fileInfo, verifyManifest, verifyMacFiles } = require('./macReleaseManifest.cjs');
const { github, inventory, inspect, publish, windowsFiles, readAsset } = require('./releaseDraft.cjs');
const { exportWindows, importWindows } = require('./windowsTransfer.cjs');
const { fromActions, runId } = require('./windowsActions.cjs');

const text = (cmd, args, input) => execFileSync(cmd, args, { input, encoding: 'utf8', windowsHide: true }).trim();
const git = (...args) => text('git', args);
const remote = 'https://github.com/' + repository + '.git';
const root = '/repos/' + repository;

function temporary() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'la-'));
}

function originUrl() {
  const url = git('remote', 'get-url', '--push', 'origin');
  if (![remote, remote.slice(0, -4), 'git@github.com:' + repository + '.git',
    'git@github.com:' + repository].includes(url)) throw new Error('Check the origin push URL.');
  return url;
}

function revision(feedOnly = false) {
  if (git('status', '--porcelain')) throw new Error('Commit or set aside local edits first.');
  const sha = git('rev-parse', '--verify', 'HEAD');
  manifest(sha, []);
  // A failed feed update can be retried at the original published commit
  // even after dev moves on. updateFeed independently verifies that release.
  if (feedOnly) return { branch: tag, sha };
  const branch = git('symbolic-ref', '--short', 'HEAD');
  if (!['dev', 'master'].includes(branch)) throw new Error('Build from dev or master.');
  if (git('ls-remote', '--exit-code', originUrl(), 'refs/heads/' + branch).split(/\s/)[0] !== sha) {
    throw new Error('Remote branch does not match HEAD. Synchronize first.');
  }
  return { branch, sha };
}

function run(command, args, options = {}, destination) {
  const child = spawn(command, args, { windowsHide: true,
    stdio: ['ignore', destination ? 'pipe' : 'inherit', 'inherit'], ...options });
  const done = new Promise((resolve, reject) => {
    child.once('error', reject);
    child.once('close', code => code === 0 ? resolve() : reject(new Error(command + ' exited with ' + code)));
  });
  if (!destination) return done;
  const download = pipeline(child.stdout, fs.createWriteStream(destination, { flags: 'wx' }));
  return Promise.all([done, download]).catch(error => { child.kill(); throw error; });
}

function sshArgs(alias, request) {
  if (!/^[a-zA-Z0-9][a-zA-Z0-9_.-]*$/.test(alias)) throw new Error('Expected an SSH config alias.');
  require('./macSsh.cjs').parse(request);
  return ['-T', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', 'ForwardAgent=no',
    '-o', 'ClearAllForwardings=yes', '-o', 'ConnectTimeout=15', '-o', 'ServerAliveInterval=30',
    '-o', 'ServerAliveCountMax=4', alias, request];
}

function ssh(request, destination) {
  return run('ssh', sshArgs(process.env.LA_MAC_HOST || 'lyricsadapter-mac', request),
    { timeout: destination ? 30 * 60_000 : 125 * 60_000 }, destination);
}

function verifyMac(dir, sha, key) {
  verifyManifest(fs.readFileSync(path.join(dir, manifestName)), sha, verifyMacFiles(dir, key), key);
}

async function buildMac({ branch, sha }, output, transfer = ssh, key) {
  await transfer('la-build ' + branch + ' ' + sha);
  const dir = path.join(output, 'signed-mac');
  fs.mkdirSync(dir);
  for (const name of [manifestName, ...names]) {
    console.log('Mac → Windows: ' + name);
    await transfer('la-read ' + sha + ' ' + name, path.join(dir, name));
  }
  verifyMac(dir, sha, key);
}

async function buildWindows({ sha }, output) {
  const temp = temporary();
  try {
    const cwd = path.join(temp, 'src');
    fs.mkdirSync(cwd);
    const archive = path.join(temp, 'source.tar');
    git('archive', '--format=tar', '--output=' + archive, sha);
    await run('tar.exe', ['-xf', archive, '-C', cwd]);
    const env = { ...process.env, TEMP: temp, TMP: temp };
    for (const name of ['GH_TOKEN', 'GITHUB_TOKEN', 'CSC_LINK', 'CSC_KEY_PASSWORD', 'SPARKLE_ED_PRIVATE_KEY']) {
      delete env[name];
    }
    await run('pwsh.exe', ['-NoProfile', '-File', 'scripts/release/buildWindowsRelease.ps1', '-OutputDir', output], { cwd, env });
    windowsFiles(output);
  } finally {
    try { fs.rmSync(temp, { recursive: true, force: true, maxRetries: 4, retryDelay: 250 }); }
    catch (error) { console.warn('Could not remove temporary build directory:', temp, error.code); }
  }
}

// Identify every file by commit and digest. Never combine an old partial
// directory with a new build or silently replace the files under a draft.
function receipt(output, sha, key) {
  const mac = path.join(output, 'signed-mac');
  verifyMac(mac, sha, key);
  return { sha, tag, files: [...windowsFiles(output), ...[manifestName, ...names].map(n => path.join(mac, n))].map(fileInfo) };
}

async function prepare(ref, directory, { mac = buildMac, windows = buildWindows, key, check = ssh } = {}) {
  const output = path.join(directory, 'local-' + ref.sha);
  const record = 'verified.json';
  if (fs.existsSync(output)) {
    const saved = JSON.parse(fs.readFileSync(path.join(output, record), 'utf8'));
    if (!isDeepStrictEqual(saved, receipt(output, ref.sha, key))) throw new Error('Local release files changed.');
    console.log('Reusing verified files: ' + output);
    return output;
  }
  await check('la-check');
  fs.mkdirSync(directory, { recursive: true });
  const staging = fs.mkdtempSync(path.join(directory, '.building-'));
  try {
    const results = await Promise.allSettled([mac(ref, staging), windows(ref, staging)]);
    const failed = results.filter(r => r.status === 'rejected');
    if (failed.length) throw new Error(failed.map(r => r.reason.message).join('\n'));
    fs.writeFileSync(path.join(staging, record), JSON.stringify(receipt(staging, ref.sha, key), null, 2), { flag: 'wx' });
    fs.renameSync(staging, output);
    return output;
  } finally { fs.rmSync(staging, { recursive: true, force: true }); }
}

function copyLocalMac(ref, directory, staging, key) {
  const source = path.join(directory, 'mac-' + ref.sha);
  verifyMac(source, ref.sha, key);
  const dest = path.join(staging, 'signed-mac');
  fs.mkdirSync(dest);
  for (const name of [manifestName, ...names]) fs.copyFileSync(path.join(source, name), path.join(dest, name));
}

async function buildOnMac(ref, directory, requested) {
  const batch = path.join(directory, 'local-' + ref.sha);
  if (requested !== undefined && fs.existsSync(batch)) {
    const record = path.join(batch, 'windows-actions.json');
    if (!fs.existsSync(record) || JSON.parse(fs.readFileSync(record, 'utf8')).id !== runId(requested)) {
      throw new Error('A different verified batch already exists for this commit.');
    }
  }
  const source = path.join(directory, 'mac-' + ref.sha);
  return prepare(ref, directory, {
    check: () => fs.existsSync(source) ? verifyMac(source, ref.sha) : run('node', ['scripts/release/checkMacRelease.cjs']),
    mac: async (_, staging) => {
      if (!fs.existsSync(source)) await run('/usr/bin/caffeinate', ['-di', 'bash', 'scripts/release/buildMacRelease.sh']);
      copyLocalMac(ref, directory, staging);
    },
    windows: (_, staging) => fromActions(ref, staging, requested, run),
  });
}

async function combine(ref, directory, archive, checksum, key) {
  if (fs.existsSync(path.join(directory, 'local-' + ref.sha))) {
    throw new Error('A verified batch already exists. Preserve it for publication or move it aside before importing.');
  }
  const { digest } = fileInfo(archive);
  if (checksum && digest !== 'sha256:' + checksum.toLowerCase().replace(/^sha256:/, '')) {
    throw new Error('Windows archive SHA-256 mismatch');
  }
  console.log('Windows transfer ' + digest);
  return prepare(ref, directory, {
    key, check: async () => {},
    mac: async (_, staging) => copyLocalMac(ref, directory, staging, key),
    windows: async (_, staging) => importWindows(archive, staging, ref.sha),
  });
}

function feedPlan(output) {
  const origin = originUrl();
  const ref = 'refs/heads/sparkle-feed';
  const parent = git('ls-remote', origin, ref).split(/\s/)[0];
  const temp = temporary();
  try {
    const previous = path.join(temp, 'previous.xml');
    if (parent) {
      git('fetch', '--no-tags', origin, ref);
      fs.writeFileSync(previous, execFileSync('git', ['show', parent + ':appcast.xml']));
    } else fs.writeFileSync(previous, '');
    const merged = path.join(temp, 'merged.xml');
    const python = text('uv', ['python', 'find', '--offline', '>=3.9']);
    text(python, ['scripts/release/mergeSparkleFeed.py', path.join(output, 'signed-mac/appcast.xml'), previous, merged, tag]);
    const xml = fs.readFileSync(merged);
    return { xml, ref, parent, current: xml.equals(fs.readFileSync(previous)) };
  } finally { fs.rmSync(temp, { recursive: true, force: true }); }
}

async function updateFeed(api, sha, output, planFeed = feedPlan) {
  const live = await api(root + '/releases/tags/' + encodeURIComponent(tag));
  if (live.draft !== false || live.tag_name !== tag || live.target_commitish !== sha) throw new Error('Release not public at this commit.');
  const xml = await readAsset(api, live.assets.find(a => a.name === 'appcast.xml'));
  if (!xml.equals(fs.readFileSync(path.join(output, 'signed-mac/appcast.xml')))) throw new Error('Public appcast mismatch.');
  const plan = planFeed(output);
  if (plan.current) return;
  const blob = text('git', ['hash-object', '-w', '--stdin'], plan.xml);
  const tree = text('git', ['mktree'], '100644 blob ' + blob + '\tappcast.xml\n');
  const commit = git('commit-tree', tree, ...(plan.parent ? ['-p', plan.parent] : []), '-m', 'chore: 更新 Sparkle 发布清单 ' + tag);
  git('push', '--no-follow-tags', originUrl(), commit + ':' + plan.ref);
}

async function publishLocal(api, ref, output, key) {
  const { sha, branch } = ref;
  const { id, hash } = await inventory(api, sha, branch, undefined, output, key);
  const workspace = temporary();
  try {
    // The fetched signed files must be identical to the verified local build.
    const dir = path.join(workspace, 'release-mac');
    await inspect(api, sha, id, dir, hash, key, windowsFiles(output).map(fileInfo));
    await publish(api, sha, id, hash, output, key, dir);
  } finally { fs.rmSync(workspace, { recursive: true, force: true }); }
}

async function main(mode, archive, checksum) {
  const onMac = process.platform === 'darwin';
  if (process.env.GITHUB_ACTIONS || !(onMac ? ['build', 'import', 'publish', 'feed'] :
      process.platform === 'win32' ? ['doctor', 'win', 'build', 'publish', 'feed'] : []).includes(mode)) {
    throw new Error('Use Windows for packing and Mac for importing. Publish locally on the machine with verified files.');
  }
  process.chdir(path.join(__dirname, '../..'));
  if (process.versions.node !== fs.readFileSync('.nvmrc', 'utf8').trim()) throw new Error('Select the Node version in .nvmrc.');
  if (mode === 'doctor') return ssh('la-check');
  const ref = revision(mode === 'feed');
  const directory = path.resolve('release');
  console.log(mode, tag, ref.branch, ref.sha);
  if (onMac && mode === 'build') {
    if (archive !== undefined) runId(archive);
    const output = await buildOnMac(ref, directory, archive);
    if (!isDeepStrictEqual(ref, revision())) throw new Error('Branch changed during build. Do not publish.');
    console.log('Verified both platforms. No GitHub Release created:', output);
    return;
  }
  if (mode === 'win') {
    const file = await exportWindows(ref, directory, buildWindows);
    console.log('Send this archive and its SHA-256 to the Mac:', file, fileInfo(file).digest);
    return;
  }
  if (mode === 'import') {
    if (!archive) throw new Error('Usage: npm run release:import -- <Windows.tar.gz> [SHA256]');
    const batch = await combine(ref, directory, path.resolve(archive), checksum);
    console.log('Verified both platforms. No upload:', batch);
    return;
  }
  if ((onMac || mode === 'feed') && !fs.existsSync(path.join(directory, 'local-' + ref.sha, 'verified.json'))) {
    throw new Error('Missing verified files. Run npm run release:build or restore the original batch.');
  }
  const output = await prepare(ref, directory);
  console.log('Verified local packages: ' + output);
  if (mode === 'build') return;
  const api = github(text('gh', ['auth', 'token', '--hostname', 'github.com']));
  if (mode === 'publish') {
    feedPlan(output); // Require a valid feed and working local Python before any upload.
    if (!isDeepStrictEqual(ref, revision())) throw new Error('The branch changed while building.');
    await publishLocal(api, ref, output);
  }
  await updateFeed(api, ref.sha, output);
  console.log('Sparkle feed verified for ' + tag);
}

module.exports = { sshArgs, buildMac, buildWindows, prepare, combine, publishLocal, updateFeed };
if (require.main === module) main(...process.argv.slice(2)).catch(error => {
  console.error('[Release] ' + error.message);
  process.exitCode = 1;
});

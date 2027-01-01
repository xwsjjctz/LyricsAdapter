// SPDX-License-Identifier: GPL-3.0-only
// Installed outside any checkout. The SSH key can request a build of a trusted
// branch tip, check the signing session, or read files listed in the signed inventory.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
const { randomUUID } = require('node:crypto');
const { pipeline } = require('node:stream/promises');
const { setTimeout: sleep } = require('node:timers/promises');

const root = path.join(os.homedir(), '.lyricsadapter-ssh');
const label = 'com.lyricsadapter.release';
const host = path.join(root, 'host.cjs');
const queue = path.join(root, 'queue');
const checkoutUrl = 'https://github.com/xwsjjctz/LyricsAdapter.git';
const run = (exe, args, cwd) => execFileSync(exe, args, { cwd, stdio: ['ignore', 'inherit', 'inherit'] });

function parse(command) {
  if (command === 'la-check') return { action: 'check' };
  const build = /^la-build (dev|master) ([a-f0-9]{40})$/.exec(command);
  if (build) return { action: 'build', branch: build[1], sha: build[2] };
  const read = /^la-read ([a-f0-9]{40}) ([A-Za-z0-9][A-Za-z0-9._+-]{0,179})$/.exec(command);
  if (read) return { action: 'read', sha: read[1], file: read[2] };
  throw new Error('Unsupported signing request');
}

function setup(publicFile) {
  if (!publicFile) throw new Error('Pass the path of the dedicated Windows .pub file.');
  const key = fs.readFileSync(publicFile, 'utf8').trim().split(/\s+/);
  if (key[0] !== 'ssh-ed25519' || !/^[A-Za-z0-9+/]+=*$/.test(key[1] || '')) {
    throw new Error('Expected an OpenSSH Ed25519 public key.');
  }
  execFileSync('/usr/bin/ssh-keygen', ['-lf', path.resolve(publicFile)]);
  const scripts = __dirname;
  const version = fs.readFileSync(path.join(scripts, '../../.nvmrc'), 'utf8').trim();
  if (process.version !== 'v' + version) throw new Error('Select Node ' + version + ' arm64.');
  run('/usr/bin/xcodebuild', ['-version']);
  run(process.execPath, [path.join(scripts, 'checkMacRelease.cjs')]);
  const home = os.homedir();
  const plist = path.join(home, 'Library/LaunchAgents', label + '.plist');
  const ssh = path.join(home, '.ssh');
  const auth = path.join(ssh, 'authorized_keys');
  const cli = process.execPath;
  if (![cli, root].every(s => /^\/[A-Za-z0-9_./+ -]+$/.test(s))) throw new Error('Unsupported Node or home path.');
  const rule = 'restrict,command="\\\"' + cli + '\\\" \\\"' + host + '\\\" ssh" ' + key[0] + ' ' + key[1] + ' lyricsadapter-release';
  fs.mkdirSync(ssh, { recursive: true, mode: 0o700 });
  if (fs.existsSync(auth) && !fs.lstatSync(auth).isFile()) throw new Error('Expected a regular authorized_keys file.');
  const existing = fs.existsSync(auth) ? fs.readFileSync(auth, 'utf8') : '';
  const duplicates = existing.split(/\r?\n/).filter(line => line.includes(key[1]));
  if (duplicates.some(line => !line.startsWith('restrict,command="') ||
    !line.includes(host) || !line.endsWith(' ' + key[1] + ' lyricsadapter-release'))) {
    throw new Error('Use a new dedicated key, not a shared SSH key.');
  }
  fs.mkdirSync(queue, { recursive: true, mode: 0o700 });
  fs.mkdirSync(path.dirname(plist), { recursive: true });
  const domain = 'gui/' + process.getuid();
  if (fs.existsSync(plist)) {
    if (!fs.readFileSync(plist, 'utf8').includes(host)) throw new Error('Conflicting launch agent.');
    if (fs.existsSync(path.join(root, 'busy'))) throw new Error('A signing job is in progress.');
    try { execFileSync('/bin/launchctl', ['bootout', domain + '/' + label], { stdio: 'ignore' }); }
    catch { /* A previous configuration may not be loaded yet. */ }
  }
  fs.copyFileSync(__filename, host);
  fs.copyFileSync(path.join(scripts, 'checkMacRelease.cjs'), path.join(root, 'check.cjs'));
  const config = {};
  for (const k of ['APPLE_KEYCHAIN_PROFILE', 'APPLE_KEYCHAIN', 'SPARKLE_KEYCHAIN_ACCOUNT', 'CSC_NAME']) {
    if (process.env[k]) config[k] = process.env[k];
  }
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify(config));
  // Use the logged-in user's signing session. Never send a keychain password over SSH.
  fs.writeFileSync(plist, [
    '<?xml version="1.0" encoding="UTF-8"?>', '<plist version="1.0"><dict>',
    '<key>Label</key><string>' + label + '</string>',
    '<key>ProgramArguments</key><array><string>' + cli + '</string><string>' + host + '</string><string>work</string></array>',
    '<key>QueueDirectories</key><array><string>' + queue + '</string></array>',
    '<key>StandardOutPath</key><string>' + root + '/build.log</string>',
    '<key>StandardErrorPath</key><string>' + root + '/build.log</string>',
    '</dict></plist>', '',
  ].join('\n'));
  run('/usr/bin/plutil', ['-lint', plist]);
  run('/bin/launchctl', ['bootstrap', domain, plist]);
  if (!duplicates.length) fs.appendFileSync(auth, '\n' + rule + '\n', { mode: 0o600 });
  else if (duplicates.some(line => line !== rule)) {
    const updated = existing.split(/\r?\n/).map(line => duplicates.includes(line) ? rule : line);
    const tmp = path.join(ssh, 'authorized_keys.' + randomUUID());
    fs.writeFileSync(tmp, updated.join('\n'), { flag: 'wx', mode: 0o600 });
    fs.renameSync(tmp, auth);
  }
  console.log('Configured restricted SSH access. Verify the Mac host key on Windows:');
  const fingerprint = '/etc/ssh/ssh_host_ed25519_key.pub';
  if (fs.existsSync(fingerprint)) run('/usr/bin/ssh-keygen', ['-lf', fingerprint]);
  else console.log('Enable Remote Login, then run ssh-keygen -lf ' + fingerprint);
}

function build({ branch, sha }) {
  const output = path.join(root, sha);
  const scratch = fs.mkdtempSync(path.join(root, 'checkout-'));
  try {
    const git = (...args) => run('/usr/bin/git', args, scratch);
    git('init', '--quiet');
    git('fetch', '--no-tags', '--depth=1', checkoutUrl, 'refs/heads/' + branch);
    const fetched = execFileSync('/usr/bin/git', ['rev-parse', 'FETCH_HEAD'], { cwd: scratch, encoding: 'utf8' }).trim();
    if (fetched !== sha) throw new Error('Branch changed, refusing to sign.');
    if (fs.existsSync(output)) return;
    git('checkout', '--detach', sha);
    const mask = process.umask(0o022);
    try { run('/bin/bash', ['scripts/release/buildMacRelease.sh'], scratch); }
    finally { process.umask(mask); }
    fs.renameSync(path.join(scratch, 'release/mac-' + sha), output);
  } finally {
    fs.rmSync(scratch, { recursive: true, force: true });
  }
}

function work() {
  process.env.PATH = path.dirname(process.execPath) + ':/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin';
  process.env.GIT_TERMINAL_PROMPT = '0';
  Object.assign(process.env, JSON.parse(fs.readFileSync(path.join(root, 'config.json'), 'utf8')));
  for (const id of fs.readdirSync(queue)) {
    if (!/^[0-9a-f-]{36}$/.test(id)) continue;
    const job = path.join(queue, id);
    const command = fs.readFileSync(job, 'utf8');
    const busy = path.join(root, 'busy');
    fs.renameSync(job, busy);
    let result = 'failed';
    try {
      const task = parse(command);
      if (task.action === 'check') run(process.execPath, [path.join(root, 'check.cjs')]);
      else if (task.action === 'build') build(task);
      else throw new Error('Invalid job');
      result = 'ok';
    } catch (error) { console.error(error.message); }
    fs.writeFileSync(busy, result);
    fs.renameSync(busy, path.join(root, id));
  }
}

async function serve(command) {
  const task = parse(command);
  if (task.action === 'read') {
    const dir = path.join(root, task.sha);
    const signed = 'mac-release.json';
    const { payload } = JSON.parse(fs.readFileSync(path.join(dir, signed), 'utf8'));
    if (payload.sha !== task.sha || (task.file !== signed && !payload.files.some(f => f.name === task.file))) {
      throw new Error('Unknown release file.');
    }
    const file = path.join(dir, task.file);
    if (!fs.lstatSync(file).isFile()) throw new Error('Not a release file.');
    return pipeline(fs.createReadStream(file), process.stdout);
  }
  const id = randomUUID();
  const reply = path.join(root, id);
  const pending = path.join(queue, id);
  if (fs.readdirSync(queue).length) throw new Error('Signing queue busy.');
  fs.writeFileSync(reply, command, { flag: 'wx' });
  fs.renameSync(reply, pending);
  const deadline = Date.now() + (task.action === 'check' ? 90_000 : 7_200_000);
  while (!fs.existsSync(reply)) {
    if (Date.now() > deadline) {
      fs.rmSync(pending, { force: true });
      throw new Error('Signing timed out. Check Mac login and ~/.lyricsadapter-ssh/build.log.');
    }
    await sleep(1000);
  }
  const status = fs.readFileSync(reply, 'utf8');
  fs.unlinkSync(reply);
  if (status !== 'ok') throw new Error('Mac job failed. See ~/.lyricsadapter-ssh/build.log on the Mac.');
  console.log('LyricsAdapter ' + task.action + ' ready');
}

async function main() {
  if (process.platform !== 'darwin' || process.arch !== 'arm64' || !process.getuid() || process.env.GITHUB_ACTIONS) {
    throw new Error('Use a local Apple Silicon Mac signing account without sudo.');
  }
  process.umask(0o077);
  if (process.argv[2] === 'setup') return setup(process.argv[3]);
  if (process.argv[2] === 'work') return work();
  if (process.argv[2] === 'ssh') return serve(process.env.SSH_ORIGINAL_COMMAND || '');
  throw new Error('Unexpected operation.');
}

module.exports = { parse };
if (require.main === module) main().catch(error => { console.error(error.message); process.exitCode = 1; });

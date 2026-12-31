// SPDX-License-Identifier: GPL-3.0-only
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { pipeline } = require('node:stream/promises');
const { execFileSync } = require('node:child_process');
const { Open } = require('unzipper');
const { repository, fileInfo } = require('./macReleaseManifest.cjs');
const { windowsPaths, windowsFiles } = require('./releaseDraft.cjs');

const actions = 'repos/' + repository + '/actions';
const workflow = 'verify-windows.yml';
// upload-artifact roots each ZIP at the common directory of its input files.
const artifacts = new Map([['release-win', 'release'], ['release-desktop', 'desktop/installer']]);
const gh = (...args) => execFileSync('gh', args, { encoding: 'utf8', timeout: 60000 }).trim();
const api = endpoint => JSON.parse(gh('api', '--hostname', 'github.com', endpoint));

function runId(value) {
  if (!/^[1-9]\d*$/.test(value) || !Number.isSafeInteger(Number(value))) throw new Error('Invalid Windows run ID');
  return Number(value);
}

function dispatch(branch) {
  const url = gh('workflow', 'run', workflow, '--repo', repository, '--ref', branch);
  const prefix = 'https://github.com/' + repository + '/actions/runs/';
  if (!url.startsWith(prefix)) {
    throw new Error('No Windows run URL returned. Find the run in Actions and retry npm run release:build -- <run-id>.');
  }
  return runId(url.slice(prefix.length));
}

function checkRun(job, id, ref) {
  if (job.id !== id || job.repository?.full_name !== repository || job.head_repository?.full_name !== repository ||
      job.event !== 'workflow_dispatch' || job.path !== '.github/workflows/' + workflow ||
      job.head_branch !== ref.branch || job.head_sha !== ref.sha) {
    throw new Error('Windows workflow does not match the repository, branch or commit.');
  }
  if (job.status === 'completed' && job.conclusion !== 'success') {
    throw new Error('Windows run ' + id + ' did not succeed: ' + job.conclusion);
  }
}

function checkArtifacts(list, id, ref) {
  if (list.length !== artifacts.size || new Set(list.map(a => a.name)).size !== artifacts.size) {
    throw new Error('Expected exactly one Windows installer and one native artifact archive.');
  }
  for (const a of list) {
    const source = a.workflow_run;
    if (!artifacts.has(a.name) || a.expired !== false || !Number.isSafeInteger(a.id) || a.id <= 0 ||
        source?.id !== id || source.head_sha !== ref.sha || source.head_branch !== ref.branch ||
        !Number.isSafeInteger(a.size_in_bytes) || a.size_in_bytes <= 0 || !/^sha256:[a-f0-9]{64}$/.test(a.digest)) {
      throw new Error('Invalid, expired or mismatched Windows artifact: ' + a.name);
    }
  }
}

async function unpack(zip, artifact, staging) {
  const info = fileInfo(zip);
  if (info.size !== artifact.size_in_bytes || info.digest !== artifact.digest) {
    throw new Error('GitHub artifact SHA-256 or size mismatch: ' + artifact.name);
  }
  // Write regular files to fixed names only. Never let ZIP metadata choose an output path.
  const prefix = artifacts.get(artifact.name) + '/';
  const files = new Map(windowsPaths.filter(p => p.startsWith(prefix)).map(p => [p.slice(prefix.length), p]));
  const archive = await Open.file(zip);
  for (const entry of archive.files) {
    const relative = files.get(entry.path);
    const kind = (entry.externalFileAttributes >>> 16) & 0o170000;
    if (!relative || entry.type !== 'File' || (kind && kind !== 0o100000) ||
        entry.uncompressedSize <= 0 || entry.uncompressedSize > 2 ** 31) {
      throw new Error('Unexpected Windows artifact entry: ' + entry.path);
    }
    files.delete(entry.path);
    const output = path.join(staging, relative);
    fs.mkdirSync(path.dirname(output), { recursive: true });
    let remaining = entry.uncompressedSize;
    await pipeline(entry.stream(), async function* (chunks) {
      for await (const chunk of chunks) {
        remaining -= chunk.length;
        if (remaining < 0) throw new Error('Oversized artifact entry: ' + relative);
        yield chunk;
      }
    }, fs.createWriteStream(output, { flags: 'wx' }));
    if (remaining !== 0) throw new Error('Incomplete artifact entry: ' + relative);
  }
  return archive.files.length;
}

async function fromActions(ref, staging, requested, run) {
  const id = requested === undefined ? dispatch(ref.branch) : runId(requested);
  const endpoint = actions + '/runs/' + id;
  console.log('Windows: https://github.com/' + repository + '/actions/runs/' + id);
  console.log('Resume this build: npm run release:build -- ' + id);
  const job = api(endpoint);
  checkRun(job, id, ref);
  if (job.status !== 'completed') {
    await run('gh', ['run', 'watch', String(id), '--repo', repository, '--exit-status', '--compact', '--interval', '15'],
      { timeout: 120 * 60_000 });
  }
  const completed = api(endpoint);
  checkRun(completed, id, ref);
  if (completed.status !== 'completed') throw new Error('Windows build not complete.');
  const { artifacts: list } = api(endpoint + '/artifacts');
  checkArtifacts(list, id, ref);
  // Both writers must stop before prepare() can clean its private staging folder.
  const results = await Promise.allSettled(list.map(async a => {
    const zip = path.join(staging, a.name + '.zip');
    console.log('Downloading ' + a.name + ' ' + a.digest);
    await run('gh', ['api', '--hostname', 'github.com', actions + '/artifacts/' + a.id + '/zip'],
      { timeout: 30 * 60_000 }, zip);
    const count = await unpack(zip, a, staging);
    fs.unlinkSync(zip);
    return count;
  }));
  const count = results.reduce((total, result) => {
    if (result.status === 'rejected') throw result.reason;
    return total + result.value;
  }, 0);
  if (windowsFiles(staging).length !== count) throw new Error('Unexpected files outside Windows update metadata.');
  const receipt = { id, sha: ref.sha, artifacts: list.map(({ id, name, digest }) => ({ id, name, digest })) };
  fs.writeFileSync(path.join(staging, 'windows-actions.json'), JSON.stringify(receipt, null, 2) + '\n', { flag: 'wx' });
}

module.exports = { fromActions, runId, checkRun, checkArtifacts, unpack };

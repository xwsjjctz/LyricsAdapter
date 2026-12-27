// SPDX-License-Identifier: GPL-3.0-only
'use strict';

// Stage a signed Mac release locally or on a GitHub-hosted publisher.
// Never replace assets or delete a failed draft.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { version } = require('../package.json');
const { repository, tag, prerelease, manifestName, names, digest, fileInfo,
  verifyManifest, verifyMacFiles } = require('./macReleaseManifest.cjs');

const git = (...args) => execFileSync('git', args, { encoding: 'utf8' }).trim();
const macNames = [...names, manifestName];
const root = '/repos/' + repository;
const releases = root + '/releases';

function github(token) {
  return async (endpoint, { method = 'GET', body, file, binary = false } = {}) => {
    const host = file ? 'uploads.github.com' : 'api.github.com';
    const response = await fetch('https://' + host + endpoint, {
      method, headers: {
        Authorization: 'Bearer ' + token,
        Accept: binary ? 'application/octet-stream' : 'application/vnd.github+json',
        'Content-Type': file ? 'application/octet-stream' : 'application/json',
        'User-Agent': 'LyricsAdapter-release',
      },
      body: file ? await fs.openAsBlob(file) : JSON.stringify(body),
      redirect: binary ? 'follow' : 'error',
    });
    if (!response.ok) throw new Error(`GitHub ${method} ${endpoint} failed (${response.status})`);
    return binary ? Buffer.from(await response.arrayBuffer()) : response.json();
  };
}

async function checkTag(api) {
  const refs = await api(root + '/git/matching-refs/tags/' + encodeURIComponent(tag));
  if (refs.some(item => item.ref === 'refs/tags/' + tag)) throw new Error(tag + ' already exists');
}

function checkDraft(draft, sha, id) {
  if (!Number.isSafeInteger(id) || id <= 0 || draft.id !== id || draft.draft !== true ||
      draft.tag_name !== tag || draft.target_commitish !== sha || draft.prerelease !== prerelease) {
    throw new Error('Expected an unpublished draft for ' + tag + ' at ' + sha);
  }
}

function checkAssets(assets, expected, allowMissing = false) {
  const remaining = new Map(expected.map(file => [file.name, file]));
  for (const asset of assets) {
    const file = remaining.get(asset.name);
    if (!file || asset.state !== 'uploaded' || file.size !== asset.size || file.digest !== asset.digest) {
      throw new Error('Unexpected, unfinished or conflicting asset: ' + asset.name);
    }
    remaining.delete(asset.name);
  }
  if (!allowMissing && remaining.size) throw new Error('Missing assets: ' + [...remaining.keys()].join(', '));
  return [...remaining.keys()];
}

async function upload(api, draft, files, expected) {
  for (const name of checkAssets(draft.assets, expected, true)) {
    const file = files.find(item => path.basename(item) === name);
    if (!file) throw new Error('Missing local file: ' + name);
    console.log('Uploading ' + name);
    await api(releases + '/' + draft.id + '/assets?name=' + encodeURIComponent(name), { method: 'POST', file });
  }
}

async function stage(api, sha, branch, dir, key, windows = []) {
  const files = macNames.map(name => path.join(dir, name));
  const info = verifyMacFiles(dir, key);
  verifyManifest(fs.readFileSync(files.at(-1)), sha, info, key);
  info.push(fileInfo(files.at(-1)));
  const ref = await api(root + '/git/ref/heads/' + branch.split('/').map(encodeURIComponent).join('/'));
  if (ref.object.sha !== sha) throw new Error('Remote branch does not match the signed commit');
  await checkTag(api);
  let draft;
  for (let page = 1; ; page++) {
    const batch = await api(releases + '?per_page=100&page=' + page);
    for (const item of batch.filter(item => item.tag_name === tag)) {
      if (draft) throw new Error('Multiple releases for ' + tag);
      checkDraft(item, sha, item.id);
      if (!item.assets.some(asset => asset.name === manifestName)) {
        throw new Error('Review the existing draft without a signed manifest before continuing');
      }
      draft = item;
    }
    if (batch.length < 100) break;
  }
  if (!draft) {
    const notes = '.github/release-notes/' + tag + '.md';
    draft = await api(releases, { method: 'POST', body: {
      draft: true, tag_name: tag, target_commitish: sha, name: tag, prerelease,
      body: fs.existsSync(notes) ? fs.readFileSync(notes, 'utf8') : '', generate_release_notes: true,
    } });
  }
  checkDraft(draft, sha, draft.id);
  console.log('Draft ID: ' + draft.id);
  // Upload the signed inventory first so an interrupted stage can be resumed.
  const expected = [info.at(-1), ...info.slice(0, -1)];
  // A failed publish may have uploaded some Windows files. Only resume
  // with the exact same bytes, without accepting them as Mac artifacts.
  const macAssets = assets => assets.filter(asset => macNames.includes(asset.name));
  checkAssets(draft.assets, [...expected, ...windows], true);
  await upload(api, { ...draft, assets: macAssets(draft.assets) }, files, expected);
  const staged = await api(releases + '/' + draft.id);
  checkDraft(staged, sha, draft.id);
  checkAssets(staged.assets, [...expected, ...windows], true);
  checkAssets(macAssets(staged.assets), expected);
  return draft.id;
}

async function readAsset(api, asset) {
  if (!Number.isSafeInteger(asset?.id) || asset.state !== 'uploaded') throw new Error('Missing draft asset');
  const bytes = await api(releases + '/assets/' + asset.id, { binary: true });
  if (bytes.length !== asset.size || digest(bytes) !== asset.digest) throw new Error('Corrupt download: ' + asset.name);
  return bytes;
}

async function inspect(api, sha, id, downloadDir, expectedDigest, key, windows) {
  await checkTag(api);
  const draft = await api(releases + '/' + id);
  checkDraft(draft, sha, id);
  const assets = new Map(draft.assets.map(asset => [asset.name, asset]));
  const signed = assets.get(manifestName);
  if (!signed || signed.size > 16384 || (expectedDigest && expectedDigest !== signed.digest)) {
    throw new Error('Missing or changed macOS release manifest');
  }
  const bytes = await readAsset(api, signed);
  const files = names.map(name => {
    const asset = assets.get(name);
    if (!asset) throw new Error('Missing asset: ' + name);
    return { name, size: asset.size, digest: asset.digest };
  });
  verifyManifest(bytes, sha, files, key);
  // A retry of the final job may have uploaded a subset of its Windows files.
  // Only accept those same bytes from the same run.
  const mac = [...files, signed];
  checkAssets(draft.assets.filter(asset => macNames.includes(asset.name)), mac);
  if (draft.assets.length !== mac.length) {
    if (!downloadDir && !windows) throw new Error('Expected only macOS assets before the Windows build');
    checkAssets(draft.assets, [...mac, ...(windows ?? windowsFiles(path.dirname(downloadDir)).map(fileInfo))], true);
  }
  if (downloadDir) {
    fs.mkdirSync(downloadDir);
    for (const name of names) {
      fs.writeFileSync(path.join(downloadDir, name), await readAsset(api, assets.get(name)), { flag: 'wx' });
    }
    fs.writeFileSync(path.join(downloadDir, manifestName), bytes, { flag: 'wx' });
    verifyMacFiles(downloadDir, key);
  }
  return signed.digest;
}

function windowsFiles(workspace = '.') {
  const release = path.join(workspace, 'release');
  require('./verifyReleaseArtifacts.cjs').verifyReleaseArtifacts(release, 'win');
  const exe = path.join(release, 'LyricsAdapter-Setup-' + version + '.exe');
  const installer = path.join(workspace, 'desktop/installer');
  const feed = path.join(installer, 'releases.win.json');
  const files = [exe, exe + '.blockmap', path.join(release, 'latest.yml'),
    path.join(workspace, 'desktop/LyricsAdapter-win-x64.7z'), path.join(installer, 'LyricsAdapter-win-x64-Setup.exe'), feed];
  const { Assets: assets } = JSON.parse(fs.readFileSync(feed, 'utf8'));
  if (assets.filter(asset => asset.Type === 'Full').length !== 1) throw new Error('Expected one full Velopack update');
  for (const asset of assets) {
    if (asset.PackageId !== 'LyricsAdapter.Desktop' || asset.Version !== version ||
        !['Full', 'Delta'].includes(asset.Type) || asset.FileName !== `LyricsAdapter.Desktop-${version}-${asset.Type.toLowerCase()}.nupkg`) {
      throw new Error('Unexpected Velopack update target');
    }
    const file = path.join(installer, asset.FileName);
    const info = fileInfo(file);
    if (files.includes(file) || info.size !== asset.Size || info.digest !== 'sha256:' + asset.SHA256.toLowerCase()) {
      throw new Error('Invalid Velopack file: ' + asset.FileName);
    }
    files.push(file);
  }
  return files;
}

async function publish(api, sha, id, expectedDigest, workspace = '.', key) {
  const dir = path.join(workspace, 'release-mac');
  const mac = verifyMacFiles(dir, key);
  const signed = path.join(dir, manifestName);
  verifyManifest(fs.readFileSync(signed), sha, mac, key);
  if (fileInfo(signed).digest !== expectedDigest) throw new Error('Manifest changed since preflight');
  mac.push(fileInfo(signed));
  const files = windowsFiles(workspace);
  const expected = [...mac, ...files.map(fileInfo)];
  const endpoint = releases + '/' + id;
  const draft = await api(endpoint);
  checkDraft(draft, sha, id);
  checkAssets(draft.assets.filter(asset => macNames.includes(asset.name)), mac);
  await upload(api, draft, files, expected);
  await checkTag(api);
  const ready = await api(endpoint);
  checkDraft(ready, sha, id);
  checkAssets(ready.assets, expected);
  const published = await api(endpoint, { method: 'PATCH',
    body: { draft: false, target_commitish: sha, tag_name: tag, prerelease } });
  if (published.draft !== false || published.id !== id || published.tag_name !== tag ||
      published.prerelease !== prerelease || published.target_commitish !== sha) throw new Error('Check GitHub release status');
  console.log('Published ' + published.html_url);
}

async function inventory(api, sha, branch, draftId, workspace = '.', key) {
  const windows = windowsFiles(workspace).map(fileInfo);
  const dir = path.join(workspace, 'signed-mac');
  const id = draftId || await stage(api, sha, branch, dir, key, windows);
  const expected = draftId ? undefined : fileInfo(path.join(dir, manifestName)).digest;
  const hash = await inspect(api, sha, id, undefined, expected, key, windows);
  return { id, hash };
}

async function main(command) {
  const sha = git('rev-parse', '--verify', 'HEAD');
  if (command === 'stage') {
    if (git('status', '--porcelain')) throw new Error('Stage from a clean checkout');
    const branch = git('symbolic-ref', '--short', 'HEAD');
    const token = execFileSync('gh', ['auth', 'token', '--hostname', 'github.com'], { encoding: 'utf8' }).trim();
    const id = await stage(github(token), sha, branch, 'release/mac-' + sha);
    console.log('Draft ready. To build Windows and PUBLISH both platforms:');
    console.log(`gh workflow run release.yml --repo ${repository} --ref '${branch.replaceAll("'", "'\\''")}' -f publish=true -f expected_sha=${sha} -f draft_id=${id}`);
    return;
  }
  const env = process.env;
  const automatic = command === 'inventory' && !env.DRAFT_ID;
  const id = automatic ? undefined : Number(env.DRAFT_ID);
  if (env.GITHUB_ACTIONS !== 'true' || env.GITHUB_EVENT_NAME !== 'workflow_dispatch' ||
      env.GITHUB_REPOSITORY !== repository || env.GITHUB_SHA !== sha || !env.GH_TOKEN ||
      env.RUNNER_ENVIRONMENT !== 'github-hosted' || env.GITHUB_JOB !== 'release' ||
      !['refs/heads/dev', 'refs/heads/master'].includes(env.GITHUB_REF) ||
      (!automatic && (!/^[1-9]\d*$/.test(env.DRAFT_ID) || !Number.isSafeInteger(id)))) {
    throw new Error('Invalid release workflow context or draft ID');
  }
  const api = github(env.GH_TOKEN);
  if (command === 'inventory') {
    const result = await inventory(api, sha, env.GITHUB_REF_NAME, id);
    fs.appendFileSync(env.GITHUB_OUTPUT, `id=${result.id}\nmanifest=${result.hash}\n`);
    return;
  }
  if (!env.MAC_MANIFEST) throw new Error('Missing preflight digest');
  if (command === 'download') return inspect(api, sha, id, 'release-mac', env.MAC_MANIFEST);
  if (command === 'publish') return publish(api, sha, id, env.MAC_MANIFEST);
  throw new Error('Unknown release step');
}

module.exports = { stage, inspect, inventory, publish };
if (require.main === module) main(process.argv[2]).catch(error => {
  console.error('[Release] ' + error.message);
  process.exitCode = 1;
});

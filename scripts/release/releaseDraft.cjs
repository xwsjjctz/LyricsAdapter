// SPDX-License-Identifier: GPL-3.0-only
'use strict';

// Validate the local builds, resume the same draft and publish only after verification.
// Never replace assets or delete a failed draft.
const fs = require('node:fs');
const path = require('node:path');
const { version } = require('../../package.json');
const { repository, tag, prerelease, publicMacNames, digest, fileInfo, verifyMac } = require('./macReleaseManifest.cjs');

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

async function findOrCreateDraft(api, sha, branch) {
  const ref = await api(root + '/git/ref/heads/' + branch.split('/').map(encodeURIComponent).join('/'));
  if (ref.object.sha !== sha) throw new Error('Remote branch does not match the signed commit');
  await checkTag(api);
  let draft;
  for (let page = 1; ; page++) {
    const batch = await api(releases + '?per_page=100&page=' + page);
    for (const item of batch.filter(item => item.tag_name === tag)) {
      if (draft) throw new Error('Multiple releases for ' + tag);
      checkDraft(item, sha, item.id);
      // The first upload binds a resumed draft to the locally signed ZIP.
      if (!item.assets.some(asset => asset.name === publicMacNames[0])) {
        throw new Error('Review the existing draft without a signed ZIP before continuing');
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
  return draft;
}

async function readAsset(api, asset) {
  if (!Number.isSafeInteger(asset?.id) || asset.state !== 'uploaded') throw new Error('Missing draft asset');
  const bytes = await api(releases + '/assets/' + asset.id, { binary: true });
  if (bytes.length !== asset.size || digest(bytes) !== asset.digest) throw new Error('Corrupt download: ' + asset.name);
  return bytes;
}

const feed = 'desktop/installer/releases.win.json';
const windowsInstallers = ['desktop/installer/LyricsAdapter-win-x64-Setup.exe', feed];
const packagePath = type => `desktop/installer/LyricsAdapter.Desktop-${version}-${type.toLowerCase()}.nupkg`;
const windowsPaths = [...windowsInstallers, packagePath('Full'), packagePath('Delta')];

function windowsFiles(workspace = '.') {
  const files = windowsInstallers.map(name => path.join(workspace, name));
  const { Assets: assets } = JSON.parse(fs.readFileSync(path.join(workspace, feed), 'utf8'));
  if (!Array.isArray(assets) || assets.length !== 2 ||
      !['Full', 'Delta'].every(type => assets.some(asset => asset.Type === type))) {
    throw new Error('Expected one full and one delta Velopack update');
  }
  for (const asset of assets) {
    if (asset.PackageId !== 'LyricsAdapter.Desktop' || asset.Version !== version ||
        !['Full', 'Delta'].includes(asset.Type) || asset.FileName !== path.basename(packagePath(asset.Type))) {
      throw new Error('Unexpected Velopack update target');
    }
    const file = path.join(workspace, packagePath(asset.Type));
    const info = fileInfo(file);
    if (files.includes(file) || info.size !== asset.Size || info.digest !== 'sha256:' + asset.SHA256.toLowerCase()) {
      throw new Error('Invalid Velopack file: ' + asset.FileName);
    }
    files.push(file);
  }
  return files;
}

// The signed inventory and appcast stay local. Only these native files can be uploaded.
function releaseFiles(workspace, sha, key) {
  const dir = path.join(workspace, 'signed-mac');
  const mac = verifyMac(dir, sha, key);
  const windows = windowsFiles(workspace);
  return {
    paths: [...publicMacNames.map(name => path.join(dir, name)), ...windows],
    expected: [...mac.filter(file => publicMacNames.includes(file.name)), ...windows.map(fileInfo)],
  };
}

async function publishLocal(api, { sha, branch }, workspace, key) {
  const { paths, expected } = releaseFiles(workspace, sha, key);
  const draft = await findOrCreateDraft(api, sha, branch);
  const id = draft.id;
  const endpoint = releases + '/' + id;
  await upload(api, draft, paths, expected);
  const staged = await api(endpoint);
  checkDraft(staged, sha, id);
  checkAssets(staged.assets, expected);
  // Compare the actual downloads to the verified inventory before making anything public.
  for (const asset of staged.assets) await readAsset(api, asset);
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

async function verifyPublished(api, sha, workspace, key) {
  const live = await api(releases + '/tags/' + encodeURIComponent(tag));
  if (live.draft !== false || live.tag_name !== tag || live.target_commitish !== sha ||
      live.prerelease !== prerelease) throw new Error('Release not public at this commit.');
  const { expected } = releaseFiles(workspace, sha, key);
  checkAssets(live.assets, expected);
  await readAsset(api, live.assets.find(asset => asset.name === publicMacNames[0]));
}

module.exports = { github, publishLocal, verifyPublished, windowsFiles, windowsPaths };

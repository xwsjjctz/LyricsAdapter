// SPDX-License-Identifier: GPL-3.0-only
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { execFileSync } = require('node:child_process');
const { isDeepStrictEqual } = require('node:util');
const { buildAppcastXml, verifySparkleSignature } = require('./generateMacUpdateMetadata.cjs');
const { version } = require('../../package.json');
const lock = require('../../package-lock.json');

// Trust the public key shipped in the player, never one supplied by a draft.
const publicKey = 'ruS+UJiLZpBIuA0GqsDSRSGiYeH8ue/w6X1+ZR3oqPM=';
const repository = 'xwsjjctz/LyricsAdapter';
const tag = 'v' + version;
const prerelease = version.startsWith('0.') || version.split('+')[0].includes('-');
const manifestName = 'mac-release.json';
const base = `LyricsAdapter-${version}-mac-arm64`;
const zip = base + '.zip';
const dmg = base + '.dmg';
const names = [zip, dmg, zip + '.blockmap', 'latest-mac.yml', 'appcast.xml',
  `LyricsAdapter-Migration-${version}-mac-arm64.zip`, `LyricsAdapter-Recovery-${version}-mac-arm64.zip`];

function digest(bytes) {
  return 'sha256:' + createHash('sha256').update(bytes).digest('hex');
}

function fileInfo(file) {
  const stat = fs.lstatSync(file);
  if (!stat.isFile() || !stat.size) throw new Error(`Empty or unsafe asset: ${file}`);
  return { name: path.basename(file), size: stat.size, digest: digest(fs.readFileSync(file)) };
}

function manifest(sha, files) {
  if (!/^[a-f0-9]{40}$/.test(sha) || !/^\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+[\w.-]+)?$/.test(version)
      || version !== lock.version || version !== lock.packages[''].version) {
    throw new Error('Invalid release commit or inconsistent package versions');
  }
  // Git for Windows may check out a CRLF copy of the same committed LF file.
  const source = fs.readFileSync(path.resolve(__dirname, '../../package-lock.json'), 'utf8');
  return { format: 'LyricsAdapter-mac-arm64-v1', repository, tag, prerelease, sha,
    lock: digest(source.replace(/\r\n/g, '\n')), files };
}

function verifyManifest(bytes, sha, files, key = publicKey) {
  const { payload, signature } = JSON.parse(bytes);
  verifySparkleSignature(Buffer.from(JSON.stringify(payload)), signature, key);
  if (!isDeepStrictEqual(payload, manifest(sha, files))) {
    throw new Error('Signed macOS release does not match this commit, lockfile or assets');
  }
}

// Reconstruct the exact appcast so an otherwise valid ZIP cannot be redirected
// to another tag, release channel or repository.
function verifyMacFiles(dir, key = publicKey) {
  const files = names.map(name => fileInfo(path.join(dir, name)));
  const meta = require('./verifyReleaseArtifacts.cjs').verifyReleaseArtifacts(dir, 'mac');
  if (meta.path !== zip || meta.files.length !== 2 || meta.files[0].url !== zip
      || meta.files[1].url !== dmg || meta.sha512 !== meta.files[0].sha512
      || meta.minimumSystemVersion !== '24.0.0' || !meta.releaseDate) {
    throw new Error('Unexpected Electron macOS update targets');
  }
  const xml = fs.readFileSync(path.join(dir, 'appcast.xml'), 'utf8');
  const edSignature = xml.match(/sparkle:edSignature="([^"]+)"/)?.[1];
  verifySparkleSignature(fs.readFileSync(path.join(dir, zip)), edSignature, key);
  const expected = buildAppcastXml({ version, buildVersion: version, zipFileName: zip,
    zipSize: files[0].size, releaseDate: meta.releaseDate, edSignature, repository });
  if (xml !== expected) throw new Error('Unexpected Sparkle appcast');
  return files;
}

function signRelease(dir, sha) {
  if (!isDeepStrictEqual(fs.readdirSync(dir).sort(), [...names].sort())) {
    throw new Error('Unexpected files in the signed Mac output directory');
  }
  const payload = manifest(sha, verifyMacFiles(dir));
  const input = path.join(dir, 'unsigned-manifest.json');
  fs.writeFileSync(input, JSON.stringify(payload), { flag: 'wx' });
  try {
    const signer = 'swiftui/.build/artifacts/sparkle/Sparkle/bin/sign_update';
    const signature = execFileSync(signer, ['--account', process.env.SPARKLE_KEYCHAIN_ACCOUNT, '-p', input],
      { encoding: 'utf8' }).trim();
    const bytes = Buffer.from(JSON.stringify({ payload, signature }, null, 2) + '\n');
    verifyManifest(bytes, sha, payload.files);
    fs.writeFileSync(path.join(dir, manifestName), bytes, { flag: 'wx' });
  } finally {
    fs.unlinkSync(input);
  }
}

module.exports = { publicKey, repository, tag, prerelease, manifestName, names, digest, fileInfo,
  manifest, verifyManifest, verifyMacFiles };
if (require.main === module) signRelease(process.argv[2], process.argv[3]);

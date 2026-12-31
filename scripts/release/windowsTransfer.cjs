// SPDX-License-Identifier: GPL-3.0-only
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { isDeepStrictEqual } = require('node:util');
const tar = require('tar');
const { fileInfo, manifest, tag } = require('./macReleaseManifest.cjs');
const { windowsFiles, windowsPaths } = require('./releaseDraft.cjs');

const inventory = 'windows-release.json';

// This receipt checks identity and integrity, not the publisher's identity.
// Only import an archive supplied by the trusted Windows builder.
function windowsInventory(dir, sha) {
  const files = windowsFiles(dir).map(fileInfo);
  return { ...manifest(sha, files), format: 'LyricsAdapter-win-x64-v1' };
}

async function exportWindows(ref, directory, build) {
  fs.mkdirSync(directory, { recursive: true });
  const name = `LyricsAdapter-${tag}-win-x64-${ref.sha}.tar.gz`;
  const output = path.join(directory, name);
  if (fs.existsSync(output)) throw new Error('Already built: ' + output);
  const staging = fs.mkdtempSync(path.join(directory, '.win-build-'));
  try {
    await build(ref, staging);
    const receipt = windowsInventory(staging, ref.sha);
    fs.writeFileSync(path.join(staging, inventory), JSON.stringify(receipt, null, 2), { flag: 'wx' });
    const entries = windowsPaths.filter(file => receipt.files.some(item => item.name === path.basename(file)));
    const temp = path.join(staging, name);
    await tar.c({ cwd: staging, file: temp, portable: true, gzip: true }, [inventory, ...entries]);
    fs.copyFileSync(temp, output, fs.constants.COPYFILE_EXCL);
    return output;
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
}

function importWindows(archive, staging, sha) {
  const allowed = new Set([inventory, ...windowsPaths]);
  const seen = new Set();
  // Extract only fixed, versioned paths, never links, directories or device entries.
  tar.x({ file: archive, cwd: staging, sync: true, strict: true, noChmod: true,
    filter(name, entry) {
      if (!allowed.has(name) || seen.has(name) || entry.type !== 'File' ||
          entry.size <= 0 || entry.size > (name === inventory ? 65536 : 2 ** 31)) {
        throw new Error('Unexpected Windows transfer entry: ' + name);
      }
      seen.add(name);
      return true;
    },
  });
  const receipt = JSON.parse(fs.readFileSync(path.join(staging, inventory), 'utf8'));
  const expected = windowsInventory(staging, sha);
  if (seen.size !== expected.files.length + 1 || !isDeepStrictEqual(receipt, expected)) {
    throw new Error('Windows transfer does not match the commit, lockfile or verified files');
  }
}

module.exports = { exportWindows, importWindows };

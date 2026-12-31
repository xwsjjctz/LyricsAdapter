'use strict';

const path = require('node:path');

if (process.platform !== 'darwin') {
  throw new Error('@lyrics-adapter/macos-statusbar-native only supports macOS.');
}

if (process.arch !== 'arm64') {
  throw new Error(`Unsupported macOS architecture (arm64 only): ${process.arch}`);
}

const sourceBuild = path.join(
  __dirname,
  'build',
  'Release',
  'macos_statusbar_native.node',
);
module.exports = require(sourceBuild);

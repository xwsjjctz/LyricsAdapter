'use strict';

const fs = require('node:fs');
const path = require('node:path');
const asar = require('@electron/asar');

const mib = bytes => `${(bytes / 1024 ** 2).toFixed(2)} MiB`;

function size(file) {
  const stat = fs.statSync(file);
  if (!stat.isDirectory()) return stat.size;
  return fs.readdirSync(file).reduce((sum, entry) => sum + size(path.join(file, entry)), 0);
}

// Read the header only. Unpacked native binaries are counted on disk, not in app.asar.
function packedBytes(entry) {
  if (entry.unpacked) return 0;
  if (!entry.files) return entry.size ?? 0;
  return Object.values(entry.files).reduce((sum, child) => sum + packedBytes(child), 0);
}

function report(directory) {
  const unpacked = path.join(directory, 'win-unpacked');
  const resources = path.join(unpacked, 'resources');
  const archive = path.join(resources, 'app.asar');
  const { version } = JSON.parse(asar.extractFile(archive, 'package.json'));
  const installer = path.join(directory, `LyricsAdapter-Setup-${version}.exe`);
  const modules = asar.getRawHeader(archive).header.files.node_modules;
  const largest = Object.entries(modules?.files ?? {})
    .map(([name, entry]) => [name, packedBytes(entry)])
    .filter(([, bytes]) => bytes > 0)
    .sort((a, b) => b[1] - a[1]).slice(0, 5);
  const renderer = path.join(resources, 'dist');
  console.log(`\n${directory} (Windows x64, ${version})`);
  for (const [name, file] of Object.entries({
    Installer: installer,
    'win-unpacked': unpacked,
    '  Taskbar host': path.join(resources, 'windows-taskbar-host'),
    '  app.asar': archive,
    '  app.asar.unpacked': `${archive}.unpacked`,
    '  Renderer': renderer,
  })) console.log(`${name.padEnd(24)} ${mib(size(file))}`);
  for (const file of fs.globSync('assets/*.woff2', { cwd: renderer })) {
    console.log(`    ${file}: ${mib(size(path.join(renderer, file)))}`);
  }
  console.log('Largest packed node_modules entries:');
  for (const [name, bytes] of largest) console.log(`  ${name}: ${mib(bytes)}`);
}

const directories = process.argv.slice(2);
for (const directory of directories.length ? directories : ['release']) report(directory);

// SPDX-License-Identifier: GPL-3.0-only
const { spawnSync } = require('node:child_process');
const path = require('node:path');

const [, , mode, ...args] = process.argv;
function run(command, ...argv) {
  const result = spawnSync(command, argv, { cwd: path.resolve(__dirname, '..'), stdio: 'inherit' });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status ?? 1);
}

if (process.platform === 'darwin') {
  // SwiftPM builds the app target as a dependency of LyricsAdapterTests.
  run('xcrun', 'swift', 'test', '--package-path', 'native/swiftui', ...args);
} else if (process.platform === 'win32') {
  // The isolated migration suite references Core, so also compile the WinUI app on check.
  if (mode === 'check') {
    run('powershell.exe', '-NoProfile', '-File', 'native/winui3/Build.ps1', '-NoPlugins', '-NoTaskbar');
  }
  run('dotnet', 'run', '--project', 'native/winui3/Tests/Migration', '--', '--preview', ...args);
} else {
  console.error('Native checks require macOS (SwiftUI) or Windows (WinUI 3).');
  process.exit(1);
}

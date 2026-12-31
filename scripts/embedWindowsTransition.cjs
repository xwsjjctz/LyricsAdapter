// SPDX-License-Identifier: GPL-3.0-only
const fs = require('node:fs')
const path = require('node:path')
const crypto = require('node:crypto')

const sha256 = file => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex')

// Only the release build opts in. Keep the NSIS update feed separate from Velopack.
module.exports = function embedWindowsTransition(context, native = path.join(__dirname, '../native/winui3/.artifacts/publish-release')) {
  const version = context.packager.appInfo.version
  const installer = path.join(native, 'installer')
  const feed = JSON.parse(fs.readFileSync(path.join(installer, 'releases.win.json'), 'utf8'))
  if (!feed.Assets.some(a => a.PackageId === 'LyricsAdapter.Desktop' && a.Type === 'Full' && a.Version === version))
    throw new Error('Native and Electron versions must agree')
  const files = {}
  for (const line of fs.readFileSync(path.join(native, 'win-x64-system.files.txt'), 'utf8').trim().split(/\r?\n/)) {
    const name = line.replaceAll('\\', '/')
    if (path.isAbsolute(name) || name.split('/').includes('..')) throw new Error('Invalid native file')
    files[name] = sha256(path.join(native, 'win-x64-system', name))
  }
  for (const file of ['LyricsAdapter.exe', 'LyricsAdapter.Core.dll', 'LyricsAdapter.TaskbarHost.exe', 'Plugins/guest.mjs']) {
    if (!files[file]) throw new Error('Incomplete native app: ' + file)
  }
  const target = path.join(context.appOutDir, 'resources', 'transition')
  fs.mkdirSync(target, { recursive: true })
  const setup = path.join(target, 'Setup.exe')
  fs.copyFileSync(path.join(installer, 'LyricsAdapter-win-x64-Setup.exe'), setup)
  fs.writeFileSync(path.join(target, 'manifest.json'), JSON.stringify({ version, setup: sha256(setup), files }))
}

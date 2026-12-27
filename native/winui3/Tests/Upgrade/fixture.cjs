// SPDX-License-Identifier: GPL-3.0-only
// Test the published clients with an offline feed. Never point them at a public candidate.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { DatabaseSync } = require('node:sqlite');
const { version } = require('../../../../package.json');

const [, , mode, file] = process.argv;
const { USERPROFILE, LOCALAPPDATA, GITHUB_ACTIONS, RUNNER_ENVIRONMENT } = process.env;
assert.equal(GITHUB_ACTIONS, 'true');
assert.equal(RUNNER_ENVIRONMENT, 'github-hosted');
const song = { id: 'migration-smoke', slotId: 'local', filePath: path.join(USERPROFILE, 'fixture.wav'), playCount: 19 };
function verifyLegacy(file) {
  const db = new DatabaseSync(file, { readOnly: true });
  assert.equal(db.prepare('PRAGMA user_version').get().user_version, 1);
  const rows = db.prepare("SELECT record_json FROM tracks WHERE slot_id='local'").all();
  assert.equal(rows.length, 1);
  const track = JSON.parse(rows[0].record_json);
  assert.equal(track.filePath, song.filePath);
  assert.equal(track.playCount, song.playCount);
  db.close();
}
if (mode === 'serve') {
  const installer = 'LyricsAdapter-Setup-' + version + '.exe';
  const served = new Set(['latest.yml', installer, installer + '.blockmap']);
  const server = http.createServer((req, res) => {
    const name = new URL(req.url, 'http://localhost/').pathname.slice(1);
    // No historical blockmap on this server. The client must retry the full download.
    if (!served.has(name)) return res.writeHead(404).end();
    const source = path.join('release', name);
    res.writeHead(200, { 'Content-Length': fs.statSync(source).size });
    fs.createReadStream(source).pipe(res);
  });
  server.listen(0, '127.0.0.1', () => fs.writeFileSync(file, String(server.address().port), { flag: 'wx' }));
} else if (mode === 'seed') {
  // Let the published Electron binary itself populate SQLite from a legacy
  // library. Supply a valid, silent file so metadata refresh can read it.
  const samples = 30 * 8000 * 2;
  const wav = Buffer.alloc(44 + samples);
  wav.write('RIFF'); wav.writeUInt32LE(36 + samples, 4); wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(8000, 24); wav.writeUInt32LE(16000, 28);
  wav.writeUInt16LE(2, 32); wav.writeUInt16LE(16, 34);
  wav.write('data', 36); wav.writeUInt32LE(samples, 40);
  fs.writeFileSync(song.filePath, wav, { flag: 'wx' });
  const home = path.join(USERPROFILE, '.la');
  fs.mkdirSync(home);
  const state = { activeSlotId: 'local', localSlot: {
    currentTrackIndex: 0, currentTime: 12.5, volume: 0.37, playbackMode: 'order',
    scrollPosition: 0, filterType: 'default', categorySelection: null,
  } };
  fs.writeFileSync(path.join(home, 'users.json'), JSON.stringify({
    schemaVersion: 1, libraryInitialized: true, tracks: [song],
    settings: { la_lyrics_auto_match: 'false' }, playback: { _json: JSON.stringify(state) },
  }), { flag: 'wx' });
} else if (mode === 'legacy') {
  verifyLegacy(path.join(USERPROFILE, '.la', 'state.sqlite3'));
} else {
  assert.equal(mode, 'verify');
  verifyLegacy(file);
  const db = new DatabaseSync(path.join(LOCALAPPDATA, 'LyricsAdapter.WinUI3', 'library.sqlite'), { readOnly: true });
  assert.equal(db.prepare('PRAGMA quick_check').get().quick_check, 'ok');
  const tracks = db.prepare('SELECT data FROM songs').all();
  assert.equal(tracks.length, 1);
  const track = JSON.parse(tracks[0].data);
  assert.equal(track.FilePath, song.filePath);
  assert.equal(track.PlayCount, song.playCount);
  const state = JSON.parse(db.prepare('SELECT data FROM session WHERE id=1').get().data);
  assert.equal(state.Imported, true);
  assert.equal(state.Options.Volume, 0.37);
  db.close();
}

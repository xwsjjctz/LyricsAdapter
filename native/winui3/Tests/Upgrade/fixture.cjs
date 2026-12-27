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
const song = { id: 'migration-smoke', filePath: path.join(USERPROFILE, 'fixture.m4a'), playCount: 19 };
const lookup = db => db.prepare('SELECT record_json FROM tracks WHERE track_id = ?').get(song.id);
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
  const db = new DatabaseSync(path.join(USERPROFILE, '.la', 'state.sqlite3'));
  assert.equal(db.prepare('PRAGMA user_version').get().user_version, 1);
  db.exec('BEGIN IMMEDIATE');
  db.prepare("INSERT INTO tracks(slot_id,position,track_id,record_json) VALUES('local',0,?,?)")
    .run(song.id, JSON.stringify(song));
  const state = { activeSlotId: 'local', localSlot: { currentTrackIndex: 0, currentTime: 12.5, volume: 0.37 } };
  db.prepare('UPDATE workspace_state SET library_initialized=1, playback_json=? WHERE singleton=1')
    .run(JSON.stringify({ _json: JSON.stringify(state) }));
  db.exec('COMMIT');
  db.close();
} else {
  assert.equal(mode, 'verify');
  const old = new DatabaseSync(file, { readOnly: true });
  assert.deepEqual(JSON.parse(lookup(old).record_json), song);
  old.close();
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

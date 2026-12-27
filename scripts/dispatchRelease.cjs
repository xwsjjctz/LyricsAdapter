// SPDX-License-Identifier: GPL-3.0-only
'use strict';

const { execFileSync } = require('node:child_process');
const { repository, manifest } = require('./macReleaseManifest.cjs');

function dispatch(mode, run = (tool, ...args) => execFileSync(tool, args, { encoding: 'utf8' }).trim()) {
  if (!['rehearse', 'publish'].includes(mode)) throw new Error('Choose rehearse or publish.');
  const branch = run('git', 'symbolic-ref', '--short', 'HEAD');
  if (!['dev', 'master'].includes(branch)) throw new Error('Choose the reviewed dev or master branch.');
  if (run('git', 'status', '--porcelain')) throw new Error('Commit or set aside local changes before dispatch.');
  const sha = run('git', 'rev-parse', '--verify', 'HEAD');
  const { tag } = manifest(sha, []);
  const api = (...args) => run('gh', 'api', '--hostname', 'github.com', ...args);
  const repo = 'repos/' + repository;
  if (api(repo + '/git/ref/heads/' + branch, '--jq', '.object.sha') !== sha) {
    throw new Error('The remote branch and local commit differ. Synchronize first.');
  }
  const publish = mode === 'publish';
  console.log(`${publish ? 'Publishing' : 'Rehearsing'} ${tag} from ${branch} at ${sha}`);
  api('--method', 'POST', repo + '/actions/workflows/release.yml/dispatches',
    '-f', 'ref=' + branch, '-F', 'inputs[publish]=' + publish, '-f', 'inputs[expected_sha]=' + sha);
  console.log('https://github.com/' + repository + '/actions/workflows/release.yml');
}

module.exports = { dispatch };
if (require.main === module) {
  try { dispatch(process.argv[2]); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}

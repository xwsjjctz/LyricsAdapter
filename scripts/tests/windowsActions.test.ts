// @vitest-environment node
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it } from 'vitest';

const require = createRequire(import.meta.url);
const { repository, fileInfo } = require('../../scripts/release/macReleaseManifest.cjs');
const { runId, checkRun, checkArtifacts, unpack } = require('../../scripts/release/windowsActions.cjs');
const ref = { sha: 'a'.repeat(40), branch: 'master' };
const job = {
  id: 42, repository: { full_name: repository }, head_repository: { full_name: repository },
  path: '.github/workflows/verify-windows.yml', head_branch: ref.branch, head_sha: ref.sha,
  event: 'workflow_dispatch', status: 'completed', conclusion: 'success',
};
const archives = ['release-desktop'].map((name, i) => ({
  name, id: i + 10, expired: false, size_in_bytes: 105, digest: 'sha256:' + '1'.repeat(64),
  workflow_run: { id: job.id, head_branch: ref.branch, head_sha: ref.sha },
}));

describe('Windows Actions artifacts for Mac release', () => {
  it('only accepts a manual run of the pinned workflow for this exact revision', () => {
    expect(runId('42')).toBe(42);
    for (const invalid of ['0', '42/attempts', '-1', '999999999999999999999']) {
      expect(() => runId(invalid)).toThrow();
    }
    expect(() => checkRun(job, 42, ref)).not.toThrow();
    for (const change of [{ id: 43 }, { head_sha: 'b'.repeat(40) }, { head_branch: 'dev' },
      { head_repository: { full_name: 'other/repo' } }, { event: 'pull_request' }, { path: 'other.yml' },
      { conclusion: 'cancelled' }, { conclusion: 'failure' }]) {
      expect(() => checkRun({ ...job, ...change }, 42, ref)).toThrow();
    }
  });

  it('requires exactly one unexpired native archive tied to the run with a SHA-256 digest', () => {
    expect(() => checkArtifacts(archives, 42, ref)).not.toThrow();
    expect(() => checkArtifacts(archives.slice(1), 42, ref)).toThrow();
    expect(() => checkArtifacts([archives[0], archives[0]], 42, ref)).toThrow();
    for (const change of [{ expired: true }, { name: 'release-win' }, { digest: null }, { size_in_bytes: 0 },
      { workflow_run: { ...archives[0]!.workflow_run, id: 41 } }]) {
      expect(() => checkArtifacts([{ ...archives[0], ...change }], 42, ref)).toThrow();
    }
  });

  it.runIf(process.platform === 'darwin')('checks ZIP integrity and writes only allowlisted regular files', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'la-actions-'));
    try {
      const zip = path.join(dir, 'win.zip');
      const make = (file: string) => {
        fs.rmSync(zip, { force: true });
        execFileSync('/usr/bin/zip', ['-y', '-q', zip, file], { cwd: dir });
        const info = fileInfo(zip);
        return { ...archives[0], size_in_bytes: info.size, digest: info.digest };
      };
      fs.writeFileSync(path.join(dir, 'latest.yml'), 'legacy');
      await expect(unpack(zip, make('latest.yml'), dir)).rejects.toThrow('Unexpected');
      fs.writeFileSync(path.join(dir, 'releases.win.json'), 'metadata');
      const good = make('releases.win.json');
      await expect(unpack(zip, { ...good, digest: 'wrong' }, dir)).rejects.toThrow('SHA-256');
      await expect(unpack(zip, good, dir)).resolves.toBe(1);
      expect(fs.readFileSync(path.join(dir, 'desktop/installer/releases.win.json'), 'utf8')).toBe('metadata');
      const setup = 'LyricsAdapter-win-x64-Setup.exe';
      fs.writeFileSync(path.join(dir, setup), 'native');
      await expect(unpack(zip, make(setup), dir)).resolves.toBe(1);
      expect(fs.readFileSync(path.join(dir, 'desktop/installer', setup), 'utf8')).toBe('native');
      fs.writeFileSync(path.join(dir, 'other.exe'), 'unexpected');
      await expect(unpack(zip, make('other.exe'), dir)).rejects.toThrow('Unexpected');
      fs.unlinkSync(path.join(dir, 'releases.win.json'));
      fs.symlinkSync('other.exe', path.join(dir, 'releases.win.json'));
      await expect(unpack(zip, make('releases.win.json'), dir)).rejects.toThrow('Unexpected');
    } finally { fs.rmSync(dir, { recursive: true, force: true }); }
  });
});

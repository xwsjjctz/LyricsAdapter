// @vitest-environment node
import { createRequire } from 'node:module';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';

const require = createRequire(import.meta.url);
const { generateMacUpdateMetadata } = require('../../scripts/generateMacUpdateMetadata.cjs');
const { names, manifest, manifestName, fileInfo, digest, tag, prerelease, verifyMacFiles } =
  require('../../scripts/macReleaseManifest.cjs');
const { stage, inspect, publish } = require('../../scripts/releaseDraft.cjs');
const { version } = require('../../package.json');
const sha = 'f'.repeat(40);
const roots: string[] = [];
afterEach(() => roots.splice(0).forEach(root => fs.rmSync(root, { recursive: true, force: true })));

async function fixture() {
  const workspace = fs.mkdtempSync(path.join(os.tmpdir(), 'la-publish-'));
  roots.push(workspace);
  const dir = path.join(workspace, 'mac');
  const download = path.join(workspace, 'release-mac');
  fs.mkdirSync(dir);
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const key = publicKey.export({ format: 'der', type: 'spki' }).subarray(-32).toString('base64');
  for (const name of names) fs.writeFileSync(path.join(dir, name), name.repeat(512));
  await generateMacUpdateMetadata({ directory: dir, version, zipName: names[0], dmgName: names[1],
    edPrivateKey: privateKey.export({ format: 'pem', type: 'pkcs8' }), edPublicKey: key });
  const payload = manifest(sha, verifyMacFiles(dir, key));
  const signature = sign(null, Buffer.from(JSON.stringify(payload)), privateKey).toString('base64');
  fs.writeFileSync(path.join(dir, manifestName), JSON.stringify({ payload, signature }));

  const release = path.join(workspace, 'release');
  const installer = path.join(workspace, 'desktop/installer');
  fs.mkdirSync(release);
  fs.mkdirSync(installer, { recursive: true });
  const exe = 'LyricsAdapter-Setup-' + version + '.exe';
  fs.writeFileSync(path.join(release, exe), 'exe');
  fs.writeFileSync(path.join(release, exe + '.blockmap'), 'blockmap');
  const sha512 = createHash('sha512').update('exe').digest('base64');
  fs.writeFileSync(path.join(release, 'latest.yml'), JSON.stringify({ version, files: [{ url: exe, sha512 }] }));
  fs.writeFileSync(path.join(installer, 'LyricsAdapter-win-x64-Setup.exe'), 'setup');
  fs.writeFileSync(path.join(workspace, 'desktop/LyricsAdapter-win-x64.7z'), 'archive');
  const Assets = ['Full', 'Delta'].map(Type => {
    const FileName = `LyricsAdapter.Desktop-${version}-${Type.toLowerCase()}.nupkg`;
    fs.writeFileSync(path.join(installer, FileName), Type);
    return { Type, FileName, Version: version, PackageId: 'LyricsAdapter.Desktop', Size: Type.length,
      SHA256: createHash('sha256').update(Type).digest('hex').toUpperCase() };
  });
  fs.writeFileSync(path.join(installer, 'releases.win.json'), JSON.stringify({ Assets }));

  type Asset = { id: number; name: string; size: number; state: string; digest: string };
  const draft = { id: 42, tag_name: tag, prerelease, target_commitish: sha, draft: true, assets: [] as Asset[] };
  const bytes = new Map<number, Buffer>();
  let created = false;
  const api = async (url: string, opts: { file?: string; method?: string; body?: object } = {}) => {
    if (url.endsWith('/git/ref/heads/dev')) return { object: { sha } };
    if (url.includes('matching-refs')) return [];
    if (url.includes('/releases?')) return created ? [draft] : [];
    if (url.endsWith('/releases') && opts.method === 'POST') {
      expect(opts.body).toMatchObject({ draft: true, target_commitish: sha, tag_name: tag, prerelease });
      created = true;
      return draft;
    }
    if (url.includes('/42/assets?') && opts.file) {
      const id = bytes.size + 1;
      const info = fileInfo(opts.file);
      expect(draft.assets.some(item => item.name === info.name)).toBe(false);
      bytes.set(id, fs.readFileSync(opts.file));
      draft.assets.push({ ...info, id, state: 'uploaded' });
      return;
    }
    if (url.includes('/releases/assets/')) return bytes.get(Number(url.split('/').at(-1)));
    if (url.endsWith('/releases/42')) {
      if (opts.method === 'PATCH') {
        expect(opts.body).toEqual({ draft: false, target_commitish: sha, tag_name: tag, prerelease });
        expect(draft.assets).toHaveLength(16);
        draft.draft = false;
      }
      return draft;
    }
    throw new Error('Unexpected request ' + url);
  };
  const upload = () => stage(api, sha, 'dev', dir, key);
  const check = (commit = sha) => inspect(api, commit, 42, undefined, undefined, key);
  const fetchFiles = (hash: string) => inspect(api, sha, 42, download, hash, key);
  const finalize = (hash: string) => publish(api, sha, 42, hash, workspace, key);
  return { upload, check, fetchFiles, finalize, draft, bytes, dir, installer, key, workspace };
}

describe('local macOS and hosted Windows release', () => {
  it('requires a draft, keeps Mac signing off Actions and runs the feed only after publication', () => {
    const source = fs.readFileSync('.github/workflows/release.yml', 'utf8');
    const workflow = require('js-yaml').load(source);
    expect(Object.keys(workflow.on)).toEqual(['workflow_dispatch']);
    expect(workflow.on.workflow_dispatch.inputs.draft_id.required).toBe(true);
    expect(source).not.toMatch(/macos-latest|secrets\.(?:SPARKLE_|APPLE_|CSC_)/);
    const windowsFile = './.github/workflows/verify-windows.yml';
    expect(workflow.jobs.windows.uses).toBe(windowsFile);
    expect(workflow.jobs.windows.with).toEqual({ tag: '${{ needs.prepare.outputs.tag }}' });
    const windows = require('js-yaml').load(fs.readFileSync(windowsFile, 'utf8'));
    expect(windows.permissions).toEqual({ contents: 'read', actions: 'read' });
    expect(Object.keys(windows.on.workflow_call.inputs)).toEqual(['tag']);
    expect(windows.jobs.build['runs-on']).toBe('windows-latest');
    expect(windows.jobs.upgrade.needs).toContain('build');
    expect(windows.jobs.upgrade.strategy.matrix.previous).toEqual(['0.7.3', '0.7.4']);
    expect(workflow.jobs.windows.needs).toBe('prepare');
    expect(workflow.jobs.release.needs).toEqual(['prepare', 'windows']);
    expect(workflow.jobs.feed.needs).toContain('release');
    expect(workflow.jobs.feed.steps).toContainEqual(expect.objectContaining({
      env: expect.objectContaining({ APPCAST_SHA256: '${{ needs.release.outputs.appcast }}' }),
    }));
  });

  it('resumes the signed draft, verifies both platforms and publishes only after the last upload', async () => {
    const f = await fixture();
    await f.upload();
    expect(f.draft.draft).toBe(true);
    expect(f.draft.assets).toHaveLength(8);
    f.draft.assets.pop();
    await f.upload();
    const hash = await f.check();
    await f.fetchFiles(hash);
    await f.finalize(hash);
    expect(f.draft.draft).toBe(false);
    await expect(f.check()).rejects.toThrow('unpublished');
  });

  it('refuses different commits, injected assets, modified helpers and changed manifests', async () => {
    const f = await fixture();
    await f.upload();
    const hash = await f.check();
    await expect(f.check('a'.repeat(40))).rejects.toThrow('unpublished');
    f.draft.target_commitish = 'a'.repeat(40);
    await expect(f.check('a'.repeat(40))).rejects.toThrow('Signed macOS');
    f.draft.target_commitish = sha;
    f.draft.assets.push({ ...f.draft.assets[0]!, name: 'other.exe' });
    await expect(f.check()).rejects.toThrow('only macOS');
    f.draft.assets.pop();
    const recovery = f.draft.assets.at(-1)!;
    recovery.digest = digest(Buffer.from('bad'));
    await expect(f.check()).rejects.toThrow('Signed macOS');
    const signed = f.draft.assets[0]!;
    signed.digest = digest(Buffer.from('swap'));
    await expect(f.fetchFiles(hash)).rejects.toThrow('changed');
    expect(f.draft.draft).toBe(true);
  });

  it('resumes only byte-identical Windows uploads when the final job is retried', async () => {
    const f = await fixture();
    await f.upload();
    const hash = await f.check();
    const win = fileInfo(path.join(f.workspace, 'release/latest.yml'));
    f.draft.assets.push({ ...win, id: 80, state: 'uploaded', digest: digest(Buffer.from('other run')) });
    await expect(f.fetchFiles(hash)).rejects.toThrow('conflicting asset');
    f.draft.assets.at(-1)!.digest = win.digest;
    await f.fetchFiles(hash);
    await f.finalize(hash);
    expect(f.draft.draft).toBe(false);
  });

  it('rejects invalid manifest signatures even if GitHub reports the updated digest', async () => {
    const f = await fixture();
    await f.upload();
    const asset = f.draft.assets[0]!;
    const original = JSON.parse(f.bytes.get(asset.id)!.toString());
    const changed = Buffer.from(JSON.stringify({ ...original, signature: Buffer.alloc(64).toString('base64') }));
    asset.digest = digest(changed);
    asset.size = changed.length;
    f.bytes.set(asset.id, changed);
    await expect(f.check()).rejects.toThrow('signing keys');
    expect(f.draft.draft).toBe(true);
  });

  it('blocks redirected appcasts, incorrect downloads and damaged Windows updates', async () => {
    const f = await fixture();
    await f.upload();
    const hash = await f.check();
    const xml = path.join(f.dir, 'appcast.xml');
    fs.writeFileSync(xml, fs.readFileSync(xml, 'utf8').replace('github.com', 'example.org'));
    expect(() => verifyMacFiles(f.dir, f.key)).toThrow('appcast');
    await f.fetchFiles(hash);
    fs.appendFileSync(path.join(f.installer, `LyricsAdapter.Desktop-${version}-delta.nupkg`), 'bad');
    await expect(f.finalize(hash)).rejects.toThrow('Velopack');
    expect(f.draft.draft).toBe(true);
    expect(f.draft.assets).toHaveLength(8);
    f.bytes.set(1, Buffer.from('changed'));
    await expect(f.check()).rejects.toThrow('Corrupt download');
  });
});

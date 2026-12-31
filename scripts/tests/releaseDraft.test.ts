// @vitest-environment node
import { createRequire } from 'node:module';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';

const require = createRequire(import.meta.url);
const { generateMacUpdateMetadata } = require('../../scripts/release/generateMacUpdateMetadata.cjs');
const { names, manifest, manifestName, fileInfo, digest, tag, prerelease, verifyMacFiles } =
  require('../../scripts/release/macReleaseManifest.cjs');
const { stage, inspect, inventory, publish } = require('../../scripts/release/releaseDraft.cjs');
const { prepare, sshArgs, buildMac, combine, publishLocal, updateFeed } = require('../../scripts/release/localRelease.cjs');
const { exportWindows, importWindows } = require('../../scripts/release/windowsTransfer.cjs');
const { parse } = require('../../scripts/release/macSsh.cjs');
const { version } = require('../../package.json');
const sha = 'f'.repeat(40);
const roots: string[] = [];
afterEach(() => roots.splice(0).forEach(root => fs.rmSync(root, { recursive: true, force: true })));

async function fixture() {
  const workspace = fs.mkdtempSync(path.join(os.tmpdir(), 'la-publish-'));
  roots.push(workspace);
  const dir = path.join(workspace, 'signed-mac');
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
    if (url.endsWith('/releases/tags/' + encodeURIComponent(tag))) return draft;
    if (url.endsWith('/git/ref/heads/dev') || url.endsWith('/git/ref/heads/master')) return { object: { sha } };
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
        expect(draft.assets).toHaveLength(15);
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
  const prepare = (id?: number) => inventory(api, sha, 'dev', id, workspace, key);
  return { upload, check, fetchFiles, finalize, prepare, draft, bytes, dir, installer, key, workspace, api };
}

describe('local dual-platform release', () => {
  it('round trips separate local builds, verifies the receipt and publishes only the combined files', async () => {
    const f = await fixture();
    const ref = { sha, branch: 'master' };
    fs.renameSync(f.dir, path.join(f.workspace, 'mac-' + sha));
    const archive = await exportWindows(ref, f.workspace, async (_: unknown, dir: string) => {
      for (const folder of ['release', 'desktop']) {
        fs.cpSync(path.join(f.workspace, folder), path.join(dir, folder), { recursive: true });
      }
    });
    await expect(combine(ref, f.workspace, archive, '0'.repeat(64), f.key)).rejects.toThrow('SHA-256');
    const other = fs.mkdtempSync(path.join(f.workspace, 'other-'));
    expect(() => importWindows(archive, other, 'a'.repeat(40))).toThrow('does not match');
    const output = await combine(ref, f.workspace, archive, fileInfo(archive).digest, f.key);
    expect(f.draft.assets).toHaveLength(0);
    expect(await prepare(ref, f.workspace, { key: f.key })).toBe(output);
    await expect(combine(ref, f.workspace, archive, undefined, f.key)).rejects.toThrow('already exists');
    await publishLocal(f.api, ref, output, f.key);
    expect(f.draft.draft).toBe(false);
    expect(f.draft.assets).toHaveLength(15);
    expect(f.draft.assets.some(file => file.name.endsWith('.7z'))).toBe(false);
    expect(f.draft.assets.some(file => file.name === 'windows-release.json')).toBe(false);
  });

  it('rejects unlisted archive paths before writing any unexpected files', async () => {
    const f = await fixture();
    const archive = path.join(f.workspace, 'unsafe.tar.gz');
    await require('tar').c({ cwd: f.dir, file: archive, gzip: true }, ['appcast.xml']);
    const dest = fs.mkdtempSync(path.join(f.workspace, 'check-'));
    expect(() => importWindows(archive, dest, sha)).toThrow('Unexpected Windows transfer entry');
    expect(fs.readdirSync(dest)).toHaveLength(0);
  });

  it('matches the LF lockfile signed on Mac even with a CRLF checkout', () => {
    const file = fs.readFileSync(require.resolve('../../package-lock.json'), 'utf8');
    const lf = file.split(/\r?\n/).join('\n');
    expect(manifest(sha, []).lock).toBe(digest(Buffer.from(lf)));
  });

  it('only updates Sparkle after the same signed appcast is public at this commit', async () => {
    const f = await fixture();
    let plans = 0;
    const plan = () => { plans++; return { current: true }; };
    await f.upload();
    await expect(updateFeed(f.api, sha, f.workspace, plan)).rejects.toThrow('not public');
    await publishLocal(f.api, { sha, branch: 'dev' }, f.workspace, f.key);
    await expect(updateFeed(f.api, '0'.repeat(40), f.workspace, plan)).rejects.toThrow('not public');
    expect(plans).toBe(0);
    await updateFeed(f.api, sha, f.workspace, plan);
    expect(plans).toBe(1);
    fs.appendFileSync(path.join(f.dir, 'appcast.xml'), 'changed');
    await expect(updateFeed(f.api, sha, f.workspace, plan)).rejects.toThrow('mismatch');
    expect(plans).toBe(1);
  });

  it('restricts the SSH key to known requests and pinned branch heads', () => {
    const args = sshArgs('lyricsadapter-mac', 'la-build dev ' + sha);
    expect(args).toContain('StrictHostKeyChecking=yes');
    expect(args).toContain('ForwardAgent=no');
    expect(parse('la-build master ' + sha)).toEqual({ action: 'build', branch: 'master', sha });
    expect(() => sshArgs('-Fconfig', 'la-check')).toThrow();
    for (const command of ['', 'sh', 'la-check; echo', 'la-build other ' + sha, 'la-build dev HEAD',
      'la-read ' + sha + ' ../private', 'la-read ' + sha + ' a;echo', 'la-build dev ' + sha + '\nls']) {
      expect(() => parse(command)).toThrow();
    }
  });

  it('transfers eight Mac files, caches a verified batch and only publishes on the separate step', async () => {
    const f = await fixture();
    const ref = { sha, branch: 'dev' };
    const calls: string[] = [];
    const transfer = async (request: string, file?: string) => {
      calls.push(request);
      const task = parse(request);
      if (file) fs.copyFileSync(path.join(f.dir, task.file), file);
    };
    const builders = {
      key: f.key, check: transfer,
      mac: (_: unknown, dir: string) => buildMac(ref, dir, transfer, f.key),
      windows: async (_: unknown, dir: string) => {
        for (const folder of ['release', 'desktop']) {
          fs.cpSync(path.join(f.workspace, folder), path.join(dir, folder), { recursive: true });
        }
      },
    };
    const output = await prepare(ref, f.workspace, builders);
    expect(calls).toEqual(['la-check', 'la-build dev ' + sha,
      ...[manifestName, ...names].map(name => 'la-read ' + sha + ' ' + name)]);
    expect(await prepare(ref, f.workspace, builders)).toBe(output);
    expect(calls).toHaveLength(10);
    expect(f.draft.assets).toHaveLength(0);
    await publishLocal(f.api, ref, output, f.key);
    expect(f.draft.draft).toBe(false);
    expect(f.draft.assets).toHaveLength(15);
    fs.appendFileSync(path.join(output, 'desktop/installer/LyricsAdapter-win-x64-Setup.exe'), 'bad');
    await expect(prepare(ref, f.workspace, builders)).rejects.toThrow('changed');
  });

  it('discards an interrupted transfer and refuses modified Mac downloads', async () => {
    const f = await fixture();
    const ref = { sha, branch: 'dev' };
    await expect(prepare(ref, f.workspace, {
      check: async () => {}, mac: async () => { throw new Error('SSH disconnected'); },
      windows: async () => {}, key: f.key,
    })).rejects.toThrow('SSH disconnected');
    expect(fs.readdirSync(f.workspace).some(name => name.startsWith('local-') || name.startsWith('.building-'))).toBe(false);
    const bad = fs.mkdtempSync(path.join(f.workspace, 'bad-'));
    await expect(buildMac(ref, bad, async (request: string, file?: string) => {
      if (!file) return;
      const name = parse(request).file;
      fs.copyFileSync(path.join(f.dir, name), file);
      if (name === names[0]) fs.appendFileSync(file, 'damaged');
    }, f.key)).rejects.toThrow();
    expect(f.draft.assets).toHaveLength(0);
  });

  it('automatically stages signed Mac assets and retries only matching Windows bytes', async () => {
    const f = await fixture();
    const first = await f.prepare();
    expect(first).toEqual({ id: 42, hash: f.draft.assets[0]!.digest });
    expect(f.draft.draft).toBe(true);
    expect(await f.prepare(42)).toEqual(first);
    const file = path.join(f.workspace, 'release', 'latest.yml');
    f.draft.assets.push({ ...fileInfo(file), id: 99, state: 'uploaded' });
    expect(await f.prepare()).toEqual(first);
    f.draft.assets.at(-1)!.digest = 'sha256:bad';
    await expect(f.prepare()).rejects.toThrow('conflicting asset');
    f.draft.assets.pop();
    await f.fetchFiles(first.hash);
    await f.finalize(first.hash);
    expect(f.draft.draft).toBe(false);
  });

  it('refuses damaged inputs before creating a draft', async () => {
    const f = await fixture();
    fs.appendFileSync(path.join(f.dir, names[0]), 'corrupted');
    await expect(f.prepare()).rejects.toThrow();
    expect(f.draft.assets).toHaveLength(0);
    const other = await fixture();
    fs.writeFileSync(path.join(other.installer, 'releases.win.json'), '{"Assets":[]}');
    await expect(other.prepare()).rejects.toThrow('Velopack');
    expect(other.draft.assets).toHaveLength(0);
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

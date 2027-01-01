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
const { prepare, sshArgs, buildMac, combine, publishLocal, updateFeed } = require('../../scripts/release/localRelease.cjs');
const { exportWindows, importWindows } = require('../../scripts/release/windowsTransfer.cjs');
const { parse } = require('../../scripts/release/macSsh.cjs');
const { version } = require('../../package.json');
const sha = 'f'.repeat(40);
const publicNames = [
  `LyricsAdapter-${version}-mac-arm64.zip`, `LyricsAdapter-${version}-mac-arm64.dmg`,
  'LyricsAdapter-win-x64-Setup.exe', 'releases.win.json',
  `LyricsAdapter.Desktop-${version}-full.nupkg`, `LyricsAdapter.Desktop-${version}-delta.nupkg`,
].sort();
const roots: string[] = [];
afterEach(() => roots.splice(0).forEach(root => fs.rmSync(root, { recursive: true, force: true })));

async function fixture() {
  const workspace = fs.mkdtempSync(path.join(os.tmpdir(), 'la-publish-'));
  roots.push(workspace);
  const dir = path.join(workspace, 'signed-mac');
  fs.mkdirSync(dir);
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const key = publicKey.export({ format: 'der', type: 'spki' }).subarray(-32).toString('base64');
  for (const name of names) fs.writeFileSync(path.join(dir, name), name.repeat(512));
  await generateMacUpdateMetadata({ directory: dir, version, zipName: names[0], dmgName: names[1],
    edPrivateKey: privateKey.export({ format: 'pem', type: 'pkcs8' }), edPublicKey: key });
  const payload = manifest(sha, verifyMacFiles(dir, key));
  const signature = sign(null, Buffer.from(JSON.stringify(payload)), privateKey).toString('base64');
  fs.writeFileSync(path.join(dir, manifestName), JSON.stringify({ payload, signature }));

  const installer = path.join(workspace, 'desktop/installer');
  fs.mkdirSync(installer, { recursive: true });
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
  let interruptAfter = Infinity;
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
      if (bytes.size === interruptAfter) throw new Error('Upload interrupted');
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
        expect(draft.assets.map(asset => asset.name).sort()).toEqual(publicNames);
        draft.draft = false;
      }
      return draft;
    }
    throw new Error('Unexpected request ' + url);
  };
  const publish = () => publishLocal(api, { sha, branch: 'dev' }, workspace, key);
  const interrupt = async (count = 2) => {
    interruptAfter = count;
    await expect(publish()).rejects.toThrow('Upload interrupted');
    interruptAfter = Infinity;
    expect(draft.assets).toHaveLength(count);
    expect(draft.draft).toBe(true);
  };
  return { publish, interrupt, draft, bytes, dir, installer, key, workspace, api };
}

describe('local dual-platform release', () => {
  it('round trips separate local builds, verifies the receipt and publishes only the combined files', async () => {
    const f = await fixture();
    const ref = { sha, branch: 'master' };
    fs.renameSync(f.dir, path.join(f.workspace, 'mac-' + sha));
    const archive = await exportWindows(ref, f.workspace, async (_: unknown, dir: string) => {
      fs.cpSync(path.join(f.workspace, 'desktop'), path.join(dir, 'desktop'), { recursive: true });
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
    expect(f.draft.assets).toHaveLength(6);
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

  it('uses the local signed appcast only after verifying the exact public release and ZIP', async () => {
    const f = await fixture();
    let plans = 0;
    const plan = () => { plans++; return { current: true }; };
    const feed = (commit = sha) => updateFeed(f.api, commit, f.workspace, plan, f.key);
    await f.interrupt();
    await expect(feed()).rejects.toThrow('not public');
    await f.publish();
    await expect(feed('0'.repeat(40))).rejects.toThrow('not public');
    expect(plans).toBe(0);
    await feed();
    expect(plans).toBe(1);
    const zip = f.draft.assets[0]!;
    const original = f.bytes.get(zip.id)!;
    f.bytes.set(zip.id, Buffer.from('bad'));
    await expect(feed()).rejects.toThrow('Corrupt download');
    f.bytes.set(zip.id, original);
    fs.appendFileSync(path.join(f.dir, 'appcast.xml'), 'changed');
    await expect(feed()).rejects.toThrow('appcast');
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

  it('transfers four Mac files, caches a verified batch and only publishes on the separate step', async () => {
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
        fs.cpSync(path.join(f.workspace, 'desktop'), path.join(dir, 'desktop'), { recursive: true });
      },
    };
    const output = await prepare(ref, f.workspace, builders);
    expect(calls).toEqual(['la-check', 'la-build dev ' + sha,
      ...[manifestName, ...names].map(name => 'la-read ' + sha + ' ' + name)]);
    expect(await prepare(ref, f.workspace, builders)).toBe(output);
    expect(calls).toHaveLength(6);
    expect(f.draft.assets).toHaveLength(0);
    await publishLocal(f.api, ref, output, f.key);
    expect(f.draft.draft).toBe(false);
    expect(f.draft.assets).toHaveLength(6);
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

  it('resumes matching Mac and Windows uploads without publishing local or legacy files', async () => {
    const f = await fixture();
    fs.writeFileSync(path.join(f.dir, 'latest-mac.yml'), 'legacy');
    fs.mkdirSync(path.join(f.workspace, 'release'));
    fs.writeFileSync(path.join(f.workspace, 'release/latest.yml'), 'legacy');
    await f.interrupt(3);
    const setup = f.draft.assets[2]!;
    const original = setup.digest;
    setup.digest = 'sha256:bad';
    await expect(f.publish()).rejects.toThrow('conflicting asset');
    setup.digest = original;
    await f.publish();
    expect(f.draft.draft).toBe(false);
  });

  it('refuses damaged inputs before creating a draft', async () => {
    const f = await fixture();
    fs.appendFileSync(path.join(f.dir, names[0]), 'corrupted');
    await expect(f.publish()).rejects.toThrow();
    expect(f.draft.assets).toHaveLength(0);
    const other = await fixture();
    fs.writeFileSync(path.join(other.installer, 'releases.win.json'), '{"Assets":[]}');
    await expect(other.publish()).rejects.toThrow('Velopack');
    expect(other.draft.assets).toHaveLength(0);
  });

  it('requires a delta even with a valid full package', async () => {
    const f = await fixture();
    const file = path.join(f.installer, 'releases.win.json');
    const feed = JSON.parse(fs.readFileSync(file, 'utf8'));
    feed.Assets.pop();
    fs.writeFileSync(file, JSON.stringify(feed));
    await expect(f.publish()).rejects.toThrow('delta');
    expect(f.draft.assets).toHaveLength(0);
  });

  it('refuses different commits, injected assets and missing or conflicting signed ZIPs', async () => {
    const f = await fixture();
    await f.interrupt();
    f.draft.target_commitish = 'a'.repeat(40);
    await expect(f.publish()).rejects.toThrow('unpublished');
    f.draft.target_commitish = sha;
    f.draft.assets.push({ ...f.draft.assets[0]!, name: 'mac-release.json' });
    await expect(f.publish()).rejects.toThrow('conflicting asset');
    f.draft.assets.pop();
    f.draft.assets[0]!.digest = digest(Buffer.from('bad'));
    await expect(f.publish()).rejects.toThrow('conflicting asset');
    f.draft.assets.shift();
    await expect(f.publish()).rejects.toThrow('signed ZIP');
    expect(f.draft.draft).toBe(true);
  });

  it('rejects an invalid local manifest signature on resume', async () => {
    const f = await fixture();
    await f.interrupt();
    const file = path.join(f.dir, manifestName);
    const original = JSON.parse(fs.readFileSync(file, 'utf8'));
    fs.writeFileSync(file, JSON.stringify({ ...original, signature: Buffer.alloc(64).toString('base64') }));
    await expect(f.publish()).rejects.toThrow('signing keys');
    expect(f.draft.draft).toBe(true);
  });

  it('blocks redirected appcasts, incorrect downloads and damaged Windows updates', async () => {
    const f = await fixture();
    await f.interrupt();
    const xml = path.join(f.dir, 'appcast.xml');
    const original = fs.readFileSync(xml, 'utf8');
    fs.writeFileSync(xml, original.replace('github.com', 'example.org'));
    await expect(f.publish()).rejects.toThrow('appcast');
    fs.writeFileSync(xml, original);
    f.bytes.set(1, Buffer.from('changed'));
    await expect(f.publish()).rejects.toThrow('Corrupt download');
    fs.appendFileSync(path.join(f.installer, `LyricsAdapter.Desktop-${version}-delta.nupkg`), 'bad');
    await expect(f.publish()).rejects.toThrow('Velopack');
    expect(f.draft.draft).toBe(true);
  });
});

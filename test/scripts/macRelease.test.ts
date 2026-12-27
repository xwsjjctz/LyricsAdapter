// @vitest-environment node
import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash, generateKeyPairSync, verify } from 'node:crypto';
import { afterEach, describe, expect, it, vi } from 'vitest';

const require = createRequire(import.meta.url);
const beforePack = require('../../scripts/checkMacRelease.cjs');
const { verifyReleaseArtifacts } = require('../../scripts/verifyReleaseArtifacts.cjs');
const { generateMacUpdateMetadata, buildAppcastXml } = require('../../scripts/generateMacUpdateMetadata.cjs');
const { version } = require('../../package.json');
const credentials = { CSC_LINK: 'certificate', CSC_KEY_PASSWORD: 'password', APPLE_ID: 'developer@example.test',
  APPLE_APP_SPECIFIC_PASSWORD: 'app-password', APPLE_TEAM_ID: 'TEAM123456' };
const roots: string[] = [];
afterEach(() => roots.splice(0).forEach(root => fs.rmSync(root, { recursive: true, force: true })));

describe('macOS release prerequisites', () => {
  it('uses the local signing identity and passes the default profile to electron-builder', () => {
    const context = { electronPlatformName: 'darwin', targets: [{ name: 'dmg' }], packager: {
      platformSpecificBuildOptions: { forceCodeSigning: true, hardenedRuntime: true, notarize: true },
    } };
    try {
      for (const name of [...Object.keys(credentials), 'GITHUB_ACTIONS', 'CSC_IDENTITY_AUTO_DISCOVERY',
        'APPLE_API_KEY', 'APPLE_API_KEY_ID', 'APPLE_API_ISSUER', 'APPLE_KEYCHAIN_PROFILE']) {
        vi.stubEnv(name, undefined);
      }
      expect(beforePack.checkMacReleaseCredentials()).toEqual({ useKeychainSigning: true, profile: 'LyricsAdapter' });
      beforePack(context);
      expect(process.env['APPLE_KEYCHAIN_PROFILE']).toBe('LyricsAdapter');
      vi.stubEnv('APPLE_KEYCHAIN_PROFILE', 'custom-profile');
      beforePack(context);
      expect(process.env['APPLE_KEYCHAIN_PROFILE']).toBe('custom-profile');
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('uses the login keychain on the self-hosted Mac', () => {
    const env = { GITHUB_ACTIONS: 'true', RUNNER_ENVIRONMENT: 'self-hosted' };
    expect(beforePack.checkMacReleaseCredentials(env)).toEqual({ useKeychainSigning: true, profile: 'LyricsAdapter' });
    expect(beforePack.checkMacReleaseCredentials({ ...env, APPLE_KEYCHAIN_PROFILE: 'dedicated' }).profile)
      .toBe('dedicated');
    expect(() => beforePack.checkMacReleaseCredentials({ ...env, RUNNER_ENVIRONMENT: 'github-hosted' }))
      .toThrow('CSC_LINK');
  });

  it('never substitutes a keychain for incomplete hosted secrets or partial local credentials', () => {
    const github = { GITHUB_ACTIONS: 'true', APPLE_KEYCHAIN_PROFILE: 'local' };
    expect(() => beforePack.checkMacReleaseCredentials(github)).toThrow('CSC_LINK');
    expect(() => beforePack.checkMacReleaseCredentials({ ...github, ...credentials, APPLE_ID: '' })).toThrow('APPLE_ID');
    expect(beforePack.checkMacReleaseCredentials({ ...github, ...credentials }))
      .toEqual({ useKeychainSigning: false, profile: undefined });
    expect(() => beforePack.checkMacReleaseCredentials({ CSC_LINK: 'certificate' })).toThrow('CSC_KEY_PASSWORD');
    expect(() => beforePack.checkMacReleaseCredentials({ APPLE_ID: 'a' })).toThrow('APPLE_APP_SPECIFIC_PASSWORD');
    expect(() => beforePack.checkMacReleaseCredentials({ APPLE_API_KEY: 'key' })).toThrow('APPLE_API_KEY_ID');
    expect(() => beforePack.checkMacReleaseCredentials({ CSC_IDENTITY_AUTO_DISCOVERY: 'false' }))
      .toThrow('CSC_IDENTITY_AUTO_DISCOVERY');
  });

  it('rejects missing notarization credentials without exposing configured secrets', () => {
    expect(() => beforePack.checkMacReleaseCredentials({ ...credentials, APPLE_TEAM_ID: '' }))
      .toThrow('APPLE_TEAM_ID');
    expect(() => beforePack.checkMacReleaseCredentials(credentials)).not.toThrow();
  });

  it('permits a local directory build but prevents disabling signing for a distributable', () => {
    const context = { electronPlatformName: 'darwin', targets: [], packager: {
      platformSpecificBuildOptions: { forceCodeSigning: false, notarize: false },
    } };
    expect(() => beforePack(context)).not.toThrow();
    expect(() => beforePack({ ...context, targets: [{ name: 'dmg' }] })).toThrow('requires forceCodeSigning');
    vi.stubEnv('LYRICSADAPTER_UNSIGNED_MAC', '1');
    expect(() => beforePack({ ...context, targets: [{ name: 'dmg' }] })).not.toThrow();
    vi.unstubAllEnvs();
    expect(() => beforePack({ electronPlatformName: 'win32' })).not.toThrow();
  });

  function artifacts(extensions = ['dmg', 'zip']) {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'la-release-'));
    roots.push(directory);
    const files = extensions.map(extension => {
      const name = `LyricsAdapter-${version}-mac-arm64.${extension}`;
      const bytes = Buffer.from(`fixture ${extension}`);
      fs.writeFileSync(path.join(directory, name), bytes);
      if (extension === 'zip') fs.writeFileSync(path.join(directory, `${name}.blockmap`), 'blockmap');
      return { url: name, sha512: createHash('sha512').update(bytes).digest('base64'), size: bytes.length };
    });
    // JSON is valid YAML and avoids executing a packager or using signing credentials in unit tests.
    fs.writeFileSync(path.join(directory, 'latest-mac.yml'), JSON.stringify({ version, files }));
    return { directory, files };
  }

  it('requires the ZIP as well as the installer in the update metadata', () => {
    expect(() => verifyReleaseArtifacts(artifacts().directory, 'mac')).not.toThrow();
    expect(() => verifyReleaseArtifacts(artifacts(['dmg']).directory, 'mac')).toThrow('missing .zip');
  });

  it('requires the ZIP blockmap used by differential macOS updates', () => {
    const { directory, files } = artifacts();
    const zip = files.find(file => file.url.endsWith('.zip'))!;
    fs.unlinkSync(path.join(directory, `${zip.url}.blockmap`));
    expect(() => verifyReleaseArtifacts(directory, 'mac')).toThrow('.zip.blockmap');
  });

  it('requires the Windows installer blockmap used by differential updates', () => {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'la-release-'));
    roots.push(directory);
    const name = `LyricsAdapter-Setup-${version}.exe`;
    const bytes = Buffer.from('fixture exe');
    fs.writeFileSync(path.join(directory, name), bytes);
    const files = [{ url: name, sha512: createHash('sha512').update(bytes).digest('base64'), size: bytes.length }];
    fs.writeFileSync(path.join(directory, 'latest.yml'), JSON.stringify({ version, files }));
    expect(() => verifyReleaseArtifacts(directory, 'win')).toThrow('.exe.blockmap');
    fs.writeFileSync(path.join(directory, `${name}.blockmap`), 'blockmap');
    expect(() => verifyReleaseArtifacts(directory, 'win')).not.toThrow();
    fs.writeFileSync(path.join(directory, 'latest.yml'), JSON.stringify({
      version, files, path: 'LyricsAdapter-win-x64-Setup.exe',
    }));
    expect(() => verifyReleaseArtifacts(directory, 'win')).toThrow('Electron NSIS');
  });

  it('rejects modified artifacts and missing metadata before upload', () => {
    const { directory, files } = artifacts();
    fs.appendFileSync(path.join(directory, files[0]!.url), 'changed');
    expect(() => verifyReleaseArtifacts(directory, 'mac')).toThrow('checksum or size mismatch');
    fs.unlinkSync(path.join(directory, 'latest-mac.yml'));
    expect(() => verifyReleaseArtifacts(directory, 'mac')).toThrow();
  });

  it('keeps stable and preview releases in one feed without duplicating versions or accepting a mislabeled preview', () => {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'la-feed-'));
    roots.push(directory);
    const feed = path.join(directory, 'feed.xml');
    const fresh = path.join(directory, 'appcast.xml');
    fs.writeFileSync(feed, '');
    function merge(tag: string, stripChannel = false) {
      const xml: string = buildAppcastXml({
        version: tag, buildVersion: tag, zipFileName: `LyricsAdapter-${tag}-mac-arm64.zip`,
        zipSize: 42, releaseDate: '2026-01-01', edSignature: Buffer.alloc(64, 1).toString('base64'),
      });
      fs.writeFileSync(fresh, stripChannel ? xml.replace('<sparkle:channel>prerelease</sparkle:channel>', '') : xml);
      execFileSync(process.platform === 'win32' ? 'python' : 'python3',
        ['scripts/mergeSparkleFeed.py', fresh, feed, feed, 'v' + tag], { stdio: 'pipe' });
    }
    for (const tag of ['0.8.0', '1.0.0+build-arm64', '1.1.0-beta.1', '1.1.0-beta.1']) merge(tag);
    const xml = fs.readFileSync(feed, 'utf8');
    expect(xml.match(/<item>/g)).toHaveLength(3);
    expect(xml.match(/<sparkle:channel>prerelease/g)).toHaveLength(2);
    expect(xml).toContain('1.0.0%2Bbuild-arm64');
    expect(() => merge('0.9.0', true)).toThrow();
    expect(fs.readFileSync(feed, 'utf8')).toBe(xml);
  });

  it('generates Electron-compatible latest-mac.yml, blockmap and Ed25519-signed Sparkle appcast.xml', async () => {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'la-mac-meta-'));
    roots.push(directory);
    const zipName = `LyricsAdapter-${version}-mac-arm64.zip`;
    const dmgName = `LyricsAdapter-${version}-mac-arm64.dmg`;
    const zipBytes = Buffer.from('PK\x03\x04swiftui-signed-app-payload'.repeat(1024));
    const dmgBytes = Buffer.from('dmg-payload'.repeat(512));
    fs.writeFileSync(path.join(directory, zipName), zipBytes);
    fs.writeFileSync(path.join(directory, dmgName), dmgBytes);

    const { publicKey, privateKey } = generateKeyPairSync('ed25519');
    const pem = privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
    const edPublicKey = publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
    const request = { directory, version, zipName, dmgName, edPublicKey };
    await expect(generateMacUpdateMetadata({ ...request, edPrivateKey: '' })).rejects.toThrow('PRIVATE_KEY');
    await expect(generateMacUpdateMetadata({ ...request, edPrivateKey: pem, edPublicKey: '' })).rejects.toThrow('PUBLIC_ED_KEY');
    const other = generateKeyPairSync('ed25519').privateKey.export({ type: 'pkcs8', format: 'der' });
    await expect(generateMacUpdateMetadata({
      ...request, edPrivateKey: other.subarray(-32).toString('base64'),
    })).rejects.toThrow('do not match');
    const result = await generateMacUpdateMetadata({
      directory,
      version,
      buildVersion: version,
      zipName,
      dmgName,
      edPrivateKey: privateKey.export({ type: 'pkcs8', format: 'der' }).subarray(-32).toString('base64'),
      edPublicKey,
    });

    expect(result.edSigned).toBe(true);
    expect(() => verifyReleaseArtifacts(directory, 'mac')).not.toThrow();
    expect(require('js-yaml').load(fs.readFileSync(path.join(directory, 'latest-mac.yml'), 'utf8')))
      .toMatchObject({ minimumSystemVersion: '24.0.0' });

    const appcast = fs.readFileSync(result.appcastPath, 'utf8');
    expect(appcast).toContain(`<sparkle:shortVersionString>${version}</sparkle:shortVersionString>`);
    expect(appcast).toContain(`<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>`);
    const sigMatch = /sparkle:edSignature="([^"]+)"/.exec(appcast);
    expect(sigMatch?.[1]).toBeTruthy();
    expect(verify(null, zipBytes, publicKey, Buffer.from(sigMatch![1]!, 'base64'))).toBe(true);
    // The local SDK signs via Keychain and supplies only the resulting signature.
    const keychainRequest = { ...request, edPrivateKey: '', archiveSignature: sigMatch![1]! };
    await expect(generateMacUpdateMetadata(keychainRequest)).resolves.toMatchObject({ edSigned: true });
    fs.appendFileSync(path.join(directory, zipName), 'tampered');
    await expect(generateMacUpdateMetadata(keychainRequest)).rejects.toThrow('do not match');
  });
});

'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { createHash, createPrivateKey, createPublicKey, sign, verify } = require('node:crypto');

const REPOSITORY = 'xwsjjctz/LyricsAdapter';
const MINIMUM_MACOS_VERSION = '15.0';

function sha512Of(filePath) {
  const bytes = fs.readFileSync(filePath);
  return {
    size: bytes.length,
    sha512: createHash('sha512').update(bytes).digest('base64'),
  };
}

function escapeXml(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

/**
 * Accepts either a PEM private key or a raw 32-byte (or 64-byte seed+pub)
 * Sparkle Ed25519 base64 key and signs the update ZIP bytes.
 */
function signSparkleEd25519(zipBytes, rawPrivateKey) {
  const trimmed = String(rawPrivateKey || '').trim();
  if (!trimmed) throw new Error('Missing SPARKLE_ED_PRIVATE_KEY');
  let keyObject;
  if (trimmed.includes('BEGIN PRIVATE KEY')) {
    keyObject = createPrivateKey(trimmed);
  } else {
    const decoded = Buffer.from(trimmed, 'base64');
    if (decoded.length !== 32 && decoded.length !== 64) {
      throw new Error('SPARKLE_ED_PRIVATE_KEY must be PEM or 32/64-byte base64 Ed25519 seed.');
    }
    const seed = decoded.subarray(0, 32);
    // RFC 8410 PKCS#8 DER wrapper for a 32-byte Ed25519 private key seed.
    const pkcs8Prefix = Buffer.from('302e020100300506032b657004220420', 'hex');
    keyObject = createPrivateKey({
      key: Buffer.concat([pkcs8Prefix, seed]),
      format: 'der',
      type: 'pkcs8',
    });
  }
  if (keyObject.asymmetricKeyType !== 'ed25519') throw new Error('Expected an Ed25519 signing key');
  return sign(null, zipBytes, keyObject).toString('base64');
}

function buildAppcastXml({
  version,
  buildVersion,
  zipFileName,
  zipSize,
  releaseDate,
  edSignature,
  repository = REPOSITORY,
}) {
  const tag = `v${version}`;
  const encodedTag = encodeURIComponent(tag);
  const encodedZip = encodeURIComponent(zipFileName);
  const downloadUrl = `https://github.com/${repository}/releases/download/${encodedTag}/${encodedZip}`;
  const releaseNotesUrl = `https://github.com/${repository}/releases/tag/${encodedTag}`;
  const pubDate = new Date(releaseDate).toUTCString();
  if (!edSignature) throw new Error('Missing Sparkle signature');
  const sigAttr = ` sparkle:edSignature="${escapeXml(edSignature)}"`;
  const preview = version.startsWith('0.') || version.split('+')[0].includes('-');
  return [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">',
    '  <channel>',
    '    <title>LyricsAdapter</title>',
    `    <link>https://github.com/${escapeXml(repository)}/releases</link>`,
    '    <description>LyricsAdapter macOS updates</description>',
    '    <language>zh-Hans</language>',
    '    <item>',
    ...(preview ? ['      <sparkle:channel>prerelease</sparkle:channel>'] : []),
    `      <title>Version ${escapeXml(version)}</title>`,
    `      <link>${escapeXml(releaseNotesUrl)}</link>`,
    `      <pubDate>${escapeXml(pubDate)}</pubDate>`,
    `      <sparkle:version>${escapeXml(buildVersion)}</sparkle:version>`,
    `      <sparkle:shortVersionString>${escapeXml(version)}</sparkle:shortVersionString>`,
    `      <sparkle:minimumSystemVersion>${MINIMUM_MACOS_VERSION}</sparkle:minimumSystemVersion>`,
    `      <enclosure url="${escapeXml(downloadUrl)}" length="${zipSize}" type="application/octet-stream"${sigAttr} />`,
    '    </item>',
    '  </channel>',
    '</rss>',
    '',
  ].join('\n');
}

async function generateMacUpdateMetadata({
  directory,
  version,
  buildVersion = version,
  zipName,
  dmgName,
  releaseDate = new Date().toISOString(),
  edPrivateKey = process.env.SPARKLE_ED_PRIVATE_KEY,
  edPublicKey = process.env.SPARKLE_PUBLIC_ED_KEY,
  archiveSignature,
  repository = REPOSITORY,
}) {
  const zipPath = path.join(directory, zipName);
  const dmgPath = path.join(directory, dmgName);
  if (!fs.existsSync(zipPath)) throw new Error(`Missing macOS ZIP artifact: ${zipPath}`);
  if (!fs.existsSync(dmgPath)) throw new Error(`Missing macOS DMG artifact: ${dmgPath}`);

  const zipBytes = fs.readFileSync(zipPath);
  const edSignature = archiveSignature || signSparkleEd25519(zipBytes, edPrivateKey);
  verifySparkleSignature(zipBytes, edSignature, edPublicKey);

  const { dump } = require('js-yaml');
  const { buildBlockMap } = require('app-builder-lib/out/targets/blockmap/blockmap');
  const blockMapPath = `${zipPath}.blockmap`;
  const zipMeta = await buildBlockMap(zipPath, 'gzip', blockMapPath);
  const dmgMeta = sha512Of(dmgPath);

  // electron-updater / Squirrel.Mac metadata: enables existing signed Electron
  // macOS installations to auto-update directly into the SwiftUI native bundle.
  const latestMac = {
    version,
    // electron-updater compares os.release() (Darwin), Sparkle compares macOS.
    // macOS 15 is Darwin 24. Keep older Macs on the compatible Electron build.
    minimumSystemVersion: '24.0.0',
    files: [
      { url: zipName, sha512: zipMeta.sha512, size: zipMeta.size },
      { url: dmgName, sha512: dmgMeta.sha512, size: dmgMeta.size },
    ],
    path: zipName,
    sha512: zipMeta.sha512,
    releaseDate,
  };
  const latestMacPath = path.join(directory, 'latest-mac.yml');
  fs.writeFileSync(latestMacPath, dump(latestMac, { lineWidth: -1 }), 'utf8');

  // Sparkle 2 appcast.xml: enables future in-app updates from the SwiftUI app.
  const appcastXml = buildAppcastXml({
    version,
    buildVersion,
    zipFileName: zipName,
    zipSize: zipMeta.size,
    releaseDate,
    edSignature,
    repository,
  });
  const appcastPath = path.join(directory, 'appcast.xml');
  fs.writeFileSync(appcastPath, appcastXml, 'utf8');

  return {
    latestMacPath,
    blockMapPath,
    appcastPath,
    edSigned: Boolean(edSignature),
    zipMeta,
    dmgMeta,
  };
}

function verifySparkleSignature(bytes, signature, edPublicKey) {
  if (!/^[A-Za-z0-9+/]{86}==$/.test(signature)) throw new Error('Invalid Sparkle signature');
  const raw = Buffer.from((edPublicKey || '').trim(), 'base64');
  if (raw.length !== 32 || raw.toString('base64') !== edPublicKey) {
    throw new Error('Missing or invalid SPARKLE_PUBLIC_ED_KEY');
  }
  const publicKey = createPublicKey({
    key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), raw]),
    format: 'der', type: 'spki',
  });
  if (!verify(null, bytes, publicKey, Buffer.from(signature, 'base64'))) {
    throw new Error('Sparkle signing keys do not match');
  }
}

module.exports = {
  verifySparkleSignature,
  generateMacUpdateMetadata,
  signSparkleEd25519,
  buildAppcastXml,
};

if (require.main === module) {
  const args = process.argv.slice(2);
  const getArg = (flag, fallback) => {
    const idx = args.indexOf(flag);
    return idx >= 0 && args[idx + 1] ? args[idx + 1] : fallback;
  };
  const directory = path.resolve(getArg('--dir', 'release'));
  const pkgVersion = require('../../package.json').version;
  const version = getArg('--version', pkgVersion);
  const buildVersion = getArg('--build-version', version);
  const arch = getArg('--arch', 'arm64');
  const zipName = getArg('--zip', `LyricsAdapter-${version}-mac-${arch}.zip`);
  const dmgName = getArg('--dmg', `LyricsAdapter-${version}-mac-${arch}.dmg`);

  const archiveSignature = getArg('--ed-signature', '');
  generateMacUpdateMetadata({ directory, version, buildVersion, zipName, dmgName, archiveSignature })
    .then(result => {
      console.log(`[MacUpdateMetadata] Generated latest-mac.yml, ${path.basename(result.blockMapPath)}, and appcast.xml (edSigned=${result.edSigned}).`);
    })
    .catch(error => {
      console.error(`[MacUpdateMetadata] ${error.message}`);
      process.exitCode = 1;
    });
}

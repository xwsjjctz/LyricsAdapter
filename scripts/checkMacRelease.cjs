'use strict';

const { spawnSync } = require('node:child_process');

const signing = ['CSC_LINK', 'CSC_KEY_PASSWORD'];
const appleId = ['APPLE_ID', 'APPLE_APP_SPECIFIC_PASSWORD', 'APPLE_TEAM_ID'];
const apiKey = ['APPLE_API_KEY', 'APPLE_API_KEY_ID', 'APPLE_API_ISSUER'];
const defaultProfile = 'LyricsAdapter';

// A signing Mac uses its login keychain even under Actions. Hosted builds
// must still provide explicit credentials and cannot fall back to local ones.
function checkMacReleaseCredentials(env = process.env) {
  const github = env.GITHUB_ACTIONS === 'true' && env.RUNNER_ENVIRONMENT !== 'self-hosted';
  const useKeychainSigning = !github && !signing.some(name => env[name] != null);
  const required = useKeychainSigning ? [] : [...signing];
  let profile;
  if (github || env.APPLE_ID || env.APPLE_APP_SPECIFIC_PASSWORD) {
    required.push(...appleId);
  } else if (apiKey.some(name => env[name])) {
    required.push(...apiKey);
  } else {
    profile = env.APPLE_KEYCHAIN_PROFILE?.trim() || defaultProfile;
  }
  const missing = required.filter(name => !env[name]?.trim());
  if (missing.length) {
    throw new Error(`Missing macOS release credentials: ${missing.join(', ')}.`);
  }
  if (useKeychainSigning && env.CSC_IDENTITY_AUTO_DISCOVERY === 'false' && !env.CSC_NAME?.trim()) {
    throw new Error('Enable CSC_IDENTITY_AUTO_DISCOVERY or specify CSC_NAME for keychain signing.');
  }
  return { useKeychainSigning, profile };
}

// Run once before compiling. Keep identity names and submission history out of build logs.
function preflight() {
  const { useKeychainSigning, profile } = checkMacReleaseCredentials();
  if (useKeychainSigning) {
    const identities = spawnSync('/usr/bin/security', ['find-identity', '-v', '-p', 'codesigning'], {
      encoding: 'utf8', timeout: 15_000,
    });
    if (identities.status !== 0 || !identities.stdout.includes('"Developer ID Application:')) {
      throw new Error('No valid Developer ID Application signing identity found in the macOS keychain.');
    }
  }
  if (profile) {
    const args = ['notarytool', 'history', '--keychain-profile', profile];
    if (process.env.APPLE_KEYCHAIN) args.push('--keychain', process.env.APPLE_KEYCHAIN);
    const result = spawnSync('/usr/bin/xcrun', args, {
      stdio: ['ignore', 'ignore', 'pipe'], encoding: 'utf8', timeout: 60_000,
    });
    if (result.status !== 0) {
      if (result.stderr?.includes('No Keychain password item found')) {
        if (profile !== defaultProfile || process.env.APPLE_KEYCHAIN) {
          throw new Error('Missing notarytool profile. Check APPLE_KEYCHAIN_PROFILE and APPLE_KEYCHAIN.');
        }
        throw new Error(`Missing notarytool profile. Set APPLE_KEYCHAIN_PROFILE or run: xcrun notarytool store-credentials ${defaultProfile}`);
      }
      throw new Error('Cannot validate the notarytool profile. Check keychain access, Apple credentials and network connectivity.');
    }
  }
}

function beforePack(context) {
  if (context.electronPlatformName !== 'darwin') return;
  const options = context.packager.platformSpecificBuildOptions;
  const isLocalDirectory = context.targets.length === 0;
  const unsigned = options.forceCodeSigning === false && options.notarize === false;
  // Only explicit local Electron development commands opt in to an unsigned build.
  if (unsigned && (isLocalDirectory || process.env.LYRICSADAPTER_UNSIGNED_MAC === '1')) return;
  if (options.forceCodeSigning !== true || options.hardenedRuntime !== true || options.notarize !== true) {
    throw new Error('macOS distribution requires forceCodeSigning, hardenedRuntime and notarize.');
  }
  if (options.identity === '-' || options.identity === null || options.type === 'development') {
    throw new Error('macOS distribution requires a Developer ID Application identity.');
  }
  // The npm pre-script runs in a separate process. Set the profile here, in
  // electron-builder's process, before it resolves the notarization options.
  const { profile } = checkMacReleaseCredentials();
  if (profile) process.env.APPLE_KEYCHAIN_PROFILE = profile;
}

module.exports = beforePack;
module.exports.checkMacReleaseCredentials = checkMacReleaseCredentials;

if (require.main === module) {
  try {
    preflight();
    console.log('[MacRelease] Required signing and notarization credentials are configured.');
  } catch (error) {
    console.error(`[MacRelease] ${error.message}`);
    process.exitCode = 1;
  }
}

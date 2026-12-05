import type { TFunction } from 'i18next';
import type { GDriveSyncErrorCode, GDriveSyncState } from './gdriveSyncService';

/**
 * Localized text for a failed Drive sync.
 *
 * The service reports the state of the account and folder as a code, because
 * those are the failures a user can act on and must read in their own language.
 * Anything else keeps its technical detail below the translated headline.
 */
const HEADLINE_KEYS: Record<GDriveSyncErrorCode, string> = {
  'not-configured': 'settingsDialog.gdriveErrorNotConfigured',
  'not-authorized': 'settingsDialog.gdriveErrorNotAuthorized',
  'no-folder': 'settingsDialog.gdriveErrorNoFolder',
  'scan-truncated': 'settingsDialog.gdriveErrorTruncated',
  'sync-failed': 'settingsDialog.gdriveSyncFailed',
};

export function gdriveSyncErrorText(
  t: TFunction,
  state: Pick<GDriveSyncState, 'errorCode' | 'message'>,
): string {
  const code = state.errorCode;
  if (!code) return state.message || t('settingsDialog.gdriveSyncFailed');
  const headline = t(HEADLINE_KEYS[code]);
  // A named state needs no technical detail under it; an unnamed failure does.
  if (code !== 'sync-failed' || !state.message) return headline;
  return t('settingsDialog.gdriveSyncFailedDetail', { error: state.message });
}

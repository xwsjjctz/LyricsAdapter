import { describe, expect, it } from 'vitest';
import type { TFunction } from 'i18next';
import { gdriveSyncErrorText } from '@/services/gdrive/syncErrorText';
import type { GDriveSyncErrorCode } from '@/services/gdrive/gdriveSyncService';
import de from '@/i18n/locales/de.json';
import en from '@/i18n/locales/en.json';
import fr from '@/i18n/locales/fr.json';
import ja from '@/i18n/locales/ja.json';
import ko from '@/i18n/locales/ko.json';
import zh from '@/i18n/locales/zh.json';

// Keys stand in for translations; interpolation values are kept so the detail survives.
const t = ((key: string, options?: Record<string, unknown>) => (options ? `${key} ${JSON.stringify(options)}` : key)) as unknown as TFunction;

const text = (errorCode: GDriveSyncErrorCode | null, message = '') => gdriveSyncErrorText(t, { errorCode, message });

describe('gdriveSyncErrorText', () => {
  it('names the account and folder states the user can fix', () => {
    expect(text('not-configured')).toBe('settingsDialog.gdriveErrorNotConfigured');
    expect(text('not-authorized')).toBe('settingsDialog.gdriveErrorNotAuthorized');
    expect(text('no-folder')).toBe('settingsDialog.gdriveErrorNoFolder');
    expect(text('scan-truncated')).toBe('settingsDialog.gdriveErrorTruncated');
  });

  it('keeps the technical detail of a failure it cannot name', () => {
    expect(text('sync-failed', 'quota exceeded')).toBe('settingsDialog.gdriveSyncFailedDetail {"error":"quota exceeded"}');
    expect(text('sync-failed')).toBe('settingsDialog.gdriveSyncFailed');
    expect(text(null, 'quota exceeded')).toBe('quota exceeded');
    expect(text(null)).toBe('settingsDialog.gdriveSyncFailed');
  });
});

describe('Drive settings locale coverage', () => {
  const keys = [
    'settingsDialog.gdriveErrorNotConfigured',
    'settingsDialog.gdriveErrorNotAuthorized',
    'settingsDialog.gdriveErrorNoFolder',
    'settingsDialog.gdriveErrorTruncated',
    'settingsDialog.gdriveSyncFailed',
    'settingsDialog.gdriveSyncFailedDetail',
    'settingsDialog.gdriveReauthorize',
    'settingsDialog.gdriveSelectFolderFirst',
    'settingsDialog.gdriveSyncNeedsFolder',
    'settingsDialog.gdriveUseFolderHint',
    'settingsDialog.gdriveFolderSaveFailed',
    'settingsDialog.gdriveUseFolder',
    'settingsDialog.gdriveNoFolder',
    'settingsDialog.gdriveCurrentFolder',
  ];

  it('carries every message the panel can show in all six languages', () => {
    for (const [language, locale] of Object.entries({ zh, en, ja, ko, fr, de })) {
      const missing = keys.filter(key => !(key in locale));
      expect(missing, `${language} is missing ${missing.join(', ')}`).toEqual([]);
    }
  });
});

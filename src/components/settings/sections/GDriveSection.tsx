import React from 'react';
import { useTranslation } from 'react-i18next';
import type { SettingsTheme } from '../shared';
import Button from '../../ui/Button';
import SettingsMessage from '../SettingsMessage';
import type { GDriveSettingsModel } from '../hooks/useGDriveSettings';

// Presentational Google Drive settings card: bring-your-own OAuth client,
// sign-in status, music-folder picker and manual sync. All state lives in
// useGDriveSettings; this component only renders it.

interface GDriveSectionProps {
  theme: SettingsTheme;
  gdrive: GDriveSettingsModel;
}

const GDriveSection: React.FC<GDriveSectionProps> = ({ theme, gdrive }) => {
  const { t } = useTranslation();
  const { colors, inputStyle, inputFocus, inputBlur } = theme;
  if (!gdrive.available) return null;

  const {
    status,
    clientId,
    clientSecret,
    hasStoredSecret,
    clearStoredSecret,
    folderName,
    crumbs,
    folders,
    folderError,
    syncState,
    isSaving,
    isAuthorizing,
    isBrowsing,
    isSyncing,
    isDirty,
    message,
  } = gdrive;

  const authorized = Boolean(status?.authorized);
  const breadcrumb = crumbs.map(crumb => crumb.name).join(' / ');
  const syncProgress = syncState.total > 0 ? `${syncState.loaded}/${syncState.total}` : '';

  return (
    <section className="r-card p-4 border space-y-4" style={{ backgroundColor: colors.backgroundCard, borderColor: colors.borderLight }}>
      <header className="space-y-1">
        <h3 className="text-sm font-semibold" style={{ color: colors.textPrimary }}>
          {t('settingsDialog.gdriveTitle')}
        </h3>
        <p className="text-xs" style={{ color: colors.textMuted }}>
          {t('settingsDialog.gdriveIntro')}
        </p>
      </header>

      <ol className="text-xs space-y-1 list-decimal pl-4" style={{ color: colors.textMuted }}>
        <li>{t('settingsDialog.gdriveStep1')}</li>
        <li>{t('settingsDialog.gdriveStep2')}</li>
        <li>{t('settingsDialog.gdriveStep3')}</li>
        <li>{t('settingsDialog.gdriveStep4')}</li>
      </ol>

      <div className="space-y-3">
        <label className="block text-xs" style={{ color: colors.textSecondary }} htmlFor="gdrive-client-id">
          {t('settingsDialog.gdriveClientId')}
        </label>
        <input
          id="gdrive-client-id"
          type="text"
          value={clientId}
          onChange={event => gdrive.setClientId(event.target.value)}
          placeholder={t('settingsDialog.gdriveClientIdPlaceholder')}
          className="w-full r-control py-2.5 px-3 text-sm focus:outline-none focus:ring-0 transition-all"
          style={inputStyle}
          onFocus={inputFocus}
          onBlur={inputBlur}
        />
        <label className="block text-xs" style={{ color: colors.textSecondary }} htmlFor="gdrive-client-secret">
          {t('settingsDialog.gdriveClientSecret')}
        </label>
        <input
          id="gdrive-client-secret"
          type="password"
          value={clientSecret}
          onChange={event => gdrive.setClientSecret(event.target.value)}
          placeholder={hasStoredSecret
            ? t('settingsDialog.gdriveClientSecretStored')
            : t('settingsDialog.gdriveClientSecretPlaceholder')}
          className="w-full r-control py-2.5 px-3 text-sm focus:outline-none focus:ring-0 transition-all"
          style={inputStyle}
          onFocus={inputFocus}
          onBlur={inputBlur}
        />
        {hasStoredSecret && (
          <label className="flex items-center gap-2 text-xs" style={{ color: colors.textMuted }}>
            <input
              type="checkbox"
              checked={clearStoredSecret}
              onChange={gdrive.toggleClearStoredSecret}
            />
            {t('settingsDialog.gdriveClearSecret')}
          </label>
        )}
        <div className="flex items-center justify-end gap-3">
          {isDirty && <span className="text-xs" role="status" style={{ color: colors.textMuted }}>{t('settingsDialog.unsaved')}</span>}
          <Button variant="primary" size="sm" onClick={() => { void gdrive.saveCredentials(); }} disabled={isSaving || isAuthorizing}>
            {isSaving ? t('settingsDialog.saving') : t('settingsDialog.save')}
          </Button>
        </div>
      </div>

      <div className="space-y-2">
        <div className="text-xs" style={{ color: colors.textSecondary }}>
          {authorized
            ? t('settingsDialog.gdriveAccountConnected', { account: status?.accountEmail || t('settingsDialog.gdriveAccountUnknown') })
            : t('settingsDialog.gdriveNotConnected')}
        </div>
        <div className="flex items-center gap-2">
          <Button
            variant={authorized ? 'secondary' : 'primary'}
            size="sm"
            icon="login"
            onClick={() => { void gdrive.authorize(); }}
            disabled={isAuthorizing || isSaving}
          >
            {isAuthorizing ? t('settingsDialog.gdriveAuthorizing') : t('settingsDialog.gdriveAuthorize')}
          </Button>
          <Button
            variant="secondary"
            size="sm"
            icon="logout"
            onClick={() => { void gdrive.disconnect(); }}
            disabled={!authorized || isAuthorizing}
          >
            {t('settingsDialog.gdriveDisconnect')}
          </Button>
        </div>
      </div>

      <div className="space-y-2">
        <div className="text-xs font-medium" style={{ color: colors.textSecondary }}>
          {t('settingsDialog.gdriveFolderTitle')}
        </div>
        <div className="flex items-center gap-2">
          <Button
            variant="ghost"
            size="sm"
            icon="arrow_upward"
            onClick={() => { void gdrive.goToParent(); }}
            disabled={crumbs.length <= 1 || isBrowsing || !authorized}
            aria-label={t('settingsDialog.gdriveFolderUp')}
          />
          <Button
            variant="ghost"
            size="sm"
            icon="refresh"
            onClick={() => { void gdrive.refreshFolders(); }}
            disabled={isBrowsing || !authorized}
            aria-label={t('settingsDialog.gdriveFolderRefresh')}
          />
          <span className="text-xs truncate" style={{ color: colors.textMuted }}>{breadcrumb}</span>
          {(isBrowsing || isSyncing) && <span className="material-symbols-rounded animate-spin text-sm" aria-hidden="true">refresh</span>}
        </div>
        <div className="max-h-48 overflow-y-auto no-scrollbar border" style={{ borderColor: colors.borderLight }}>
          {isBrowsing && folders.length === 0 && (
            <div className="px-3 py-2 text-xs" style={{ color: colors.textMuted }} role="status">
              {t('settingsDialog.gdriveFolderLoading')}
            </div>
          )}
          {!isBrowsing && !authorized && (
            <div className="px-3 py-2 text-xs" style={{ color: colors.textMuted }}>
              {t('settingsDialog.gdriveFolderSignIn')}
            </div>
          )}
          {!isBrowsing && authorized && folders.length === 0 && !folderError && (
            <div className="px-3 py-2 text-xs" style={{ color: colors.textMuted }}>
              {t('settingsDialog.gdriveFolderEmpty')}
            </div>
          )}
          {folders.map(item => (
            <button
              key={item.id}
              type="button"
              className="w-full flex items-center gap-2 px-3 py-2 text-left text-xs hover:opacity-80"
              style={{ color: colors.textSecondary }}
              aria-label={t('settingsDialog.gdriveOpenFolder', { name: item.name })}
              onClick={() => { void gdrive.enterFolder(item); }}
            >
              <span className="material-symbols-rounded text-sm" aria-hidden="true">folder</span>
              <span className="truncate">{item.name}</span>
            </button>
          ))}
        </div>
        {folderError && (
          <SettingsMessage tone="error">
            {t('settingsDialog.gdriveFolderError', { error: folderError })}
          </SettingsMessage>
        )}
        <div className="flex items-center justify-between gap-3">
          <span className="text-xs truncate" style={{ color: colors.textMuted }}>
            {folderName
              ? t('settingsDialog.gdriveCurrentFolder', { name: folderName })
              : t('settingsDialog.gdriveNoFolder')}
          </span>
          <Button
            variant="secondary"
            size="sm"
            icon="check"
            onClick={() => { void gdrive.selectCurrentFolder(); }}
            disabled={isBrowsing || !authorized}
          >
            {t('settingsDialog.gdriveUseFolder')}
          </Button>
        </div>
      </div>

      <div className="space-y-2">
        <div className="flex items-center justify-between gap-3">
          <Button
            variant="secondary"
            size="sm"
            icon="sync"
            onClick={() => { void gdrive.syncNow(); }}
            disabled={isSyncing || isBrowsing || !authorized}
          >
            {isSyncing ? t('settingsDialog.gdriveSyncing') : t('settingsDialog.gdriveSync')}
          </Button>
          <span className="text-xs" role="status" style={{ color: colors.textMuted }}>
            {isSyncing && syncProgress ? t('settingsDialog.gdriveSyncProgress', { progress: syncProgress }) : ''}
          </span>
        </div>
        {syncState.status === 'error' && syncState.message && (
          <SettingsMessage tone="error">{syncState.message}</SettingsMessage>
        )}
      </div>

      {message && <SettingsMessage tone={message.tone}>{message.text}</SettingsMessage>}
    </section>
  );
};

export default GDriveSection;

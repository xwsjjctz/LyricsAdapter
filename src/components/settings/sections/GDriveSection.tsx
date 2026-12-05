import React from 'react';
import { useTranslation } from 'react-i18next';
import type { SettingsTheme } from '../shared';
import Button from '../../ui/Button';
import ConfirmDialog from '../../ConfirmDialog';
import SettingsMessage from '../SettingsMessage';
import type { GDriveSettingsModel } from '../hooks/useGDriveSettings';

// Presentational Google Drive settings card: bring-your-own OAuth client,
// sign-in status, music-folder picker and manual sync. All state lives in
// useGDriveSettings; this component only renders it. The provider is already
// named by the cloud source switcher above, so the card is only its controls.

interface GDriveSectionProps {
  theme: SettingsTheme;
  gdrive: GDriveSettingsModel;
}

const GDriveSection: React.FC<GDriveSectionProps> = ({ theme, gdrive }) => {
  const { t } = useTranslation();
  const [confirmSecretRemoval, setConfirmSecretRemoval] = React.useState(false);
  const { colors, inputStyle, inputFocus, inputBlur } = theme;
  if (!gdrive.available) return null;

  const {
    status,
    clientId,
    clientSecret,
    hasStoredSecret,
    folderId,
    folderName,
    currentFolderSelected,
    crumbs,
    folders,
    folderError,
    syncState,
    isSaving,
    isAuthorizing,
    isBrowsing,
    isSyncing,
    isDirty,
    syncError,
    message,
  } = gdrive;

  const authorized = Boolean(status?.authorized);
  const breadcrumb = crumbs.map(crumb => crumb.name).join(' / ');
  const syncProgress = syncState.total > 0 ? `${syncState.loaded}/${syncState.total}` : '';
  // Same label as the sync gate: a folder saved without a name is still selected.
  const folderLabel = folderName || folderId;

  return (
    <section className="r-card p-4 border space-y-4" style={{ backgroundColor: colors.backgroundCard, borderColor: colors.borderLight }}>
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
        <div className="flex flex-wrap items-center gap-3">
          <Button variant="primary" size="sm" onClick={() => { void gdrive.saveCredentials(); }} disabled={isSaving || isAuthorizing}>
            {isSaving ? t('settingsDialog.saving') : t('settingsDialog.save')}
          </Button>
          {hasStoredSecret && (
            <Button variant="danger" size="sm" disabled={isSaving || isAuthorizing} onClick={() => setConfirmSecretRemoval(true)}>
              {t('settingsDialog.gdriveClearSecret')}
            </Button>
          )}
          {isDirty && <span className="text-xs" role="status" style={{ color: colors.textMuted }}>{t('settingsDialog.unsaved')}</span>}
        </div>
        <ConfirmDialog
          isOpen={confirmSecretRemoval}
          title={t('settingsDialog.gdriveClearSecret')}
          message={t('settingsDialog.gdriveClearSecretConfirm')}
          confirmLabel={t('settingsDialog.gdriveClearSecret')}
          onCancel={() => setConfirmSecretRemoval(false)}
          onConfirm={() => {
            setConfirmSecretRemoval(false);
            void gdrive.removeStoredSecret();
          }}
        />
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
            {isAuthorizing
              ? t('settingsDialog.gdriveAuthorizing')
              : t(authorized ? 'settingsDialog.gdriveReauthorize' : 'settingsDialog.gdriveAuthorize')}
          </Button>
          <Button
            variant="secondary"
            size="sm"
            icon="logout"
            onClick={() => { void gdrive.disconnect(); }}
            disabled={!authorized || isAuthorizing || isSaving}
          >
            {t('settingsDialog.gdriveDisconnect')}
          </Button>
        </div>
      </div>

      <div className="space-y-2">
        <div className="text-xs font-medium" style={{ color: colors.textSecondary }}>
          {t('settingsDialog.gdriveFolderTitle')}
        </div>
        {/* The path gets its own line: the toolbar must never squeeze it. */}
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
          {(isBrowsing || isSyncing) && <span className="material-symbols-rounded animate-spin text-sm" aria-hidden="true">refresh</span>}
        </div>
        <span className="block text-xs break-words" style={{ color: colors.textMuted }}>{breadcrumb}</span>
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
          <div className="min-w-0">
            <span className="block text-xs" style={{ color: colors.textMuted }}>
              {folderLabel
                ? t('settingsDialog.gdriveCurrentFolder', { name: folderLabel })
                : t('settingsDialog.gdriveNoFolder')}
            </span>
            {authorized && !currentFolderSelected && (
              <span className="block text-xs" style={{ color: colors.textMuted }}>
                {t('settingsDialog.gdriveUseFolderHint')}
              </span>
            )}
          </div>
          <Button
            variant="secondary"
            size="sm"
            icon="check"
            onClick={() => { void gdrive.selectCurrentFolder(); }}
            disabled={isBrowsing || !authorized || currentFolderSelected}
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
            /* Without a music folder a sync can only fail, so the button waits for one. */
            disabled={isSyncing || isBrowsing || !authorized || !folderId}
          >
            {isSyncing ? t('settingsDialog.gdriveSyncing') : t('settingsDialog.gdriveSync')}
          </Button>
          <span className="text-xs" role="status" style={{ color: colors.textMuted }}>
            {isSyncing && syncProgress ? t('settingsDialog.gdriveSyncProgress', { progress: syncProgress }) : ''}
          </span>
        </div>
        {authorized && !folderId && (
          <div className="text-xs" style={{ color: colors.textMuted }}>
            {t('settingsDialog.gdriveSyncNeedsFolder')}
          </div>
        )}
        {/* One line per outcome: the sync failure comes from `syncError` only. */}
        {syncError && <SettingsMessage tone="error">{syncError}</SettingsMessage>}
      </div>

      {message && <SettingsMessage tone={message.tone}>{message.text}</SettingsMessage>}
    </section>
  );
};

export default GDriveSection;

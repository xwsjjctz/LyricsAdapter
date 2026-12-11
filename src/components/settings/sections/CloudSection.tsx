import { useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useCloudSourceHealthState } from '@/hooks/useCloudSourceHealth';
import { resolveCloudSourceIconUrl } from '@/services/covers/coverUrl';
import type { SettingsFocusBlock } from '@/types/settingsPanel';
import type { SettingsTheme } from '../shared';
import { pickCloudSource, isCloudProviderReady, type CloudPanelReadiness, type CloudSourceKey } from '../cloudSourceSelection';
import type { GDriveSettingsModel } from '../hooks/useGDriveSettings';
import type { WebdavSettingsModel } from '../hooks/useWebdavSettings';
import CloudSourceSelect from './CloudSourceSelect';
import GDriveSection from './GDriveSection';
import WebdavSection from './WebdavSection';

interface CloudSectionProps {
  theme: SettingsTheme;
  webdav: WebdavSettingsModel;
  gdrive: GDriveSettingsModel;
  /** A cloud connect guide's target card; it also selects that source. */
  initialBlock?: SettingsFocusBlock | null;
}

/**
 * The cloud settings section: one provider switcher and only the selected
 * provider's panel (123Pan or Google Drive). Both forms stay mounted in their
 * hooks, so a draft in one survives switching to the other.
 */
export default function CloudSection({ theme, webdav, gdrive, initialBlock = null }: CloudSectionProps) {
  const { t } = useTranslation();
  // Null until the person (or a connect guide) picks one, so the default can
  // still follow the stored configuration once Drive's status arrives.
  const [picked, setPicked] = useState<CloudSourceKey | null>(initialBlock);
  useEffect(() => { if (initialBlock) setPicked(initialBlock); }, [initialBlock]);

  const health = useCloudSourceHealthState();
  const readiness: CloudPanelReadiness = {
    webdavConfigured: webdav.configured,
    driveConfigured: Boolean(gdrive.status?.authorized && gdrive.folderId),
    driveAvailable: gdrive.available,
  };
  const source = picked ?? pickCloudSource(readiness);

  const options = useMemo(() => {
    const list = [{
      value: 'webdav' as CloudSourceKey,
      label: t('settingsDialog.webdavTitle'),
      iconUrl: resolveCloudSourceIconUrl('webdav'),
      ready: isCloudProviderReady(readiness.webdavConfigured, health.webdav),
    }];
    if (readiness.driveAvailable) {
      list.push({
        value: 'gdrive',
        label: t('settingsDialog.gdriveTitle'),
        iconUrl: resolveCloudSourceIconUrl('gdrive'),
        ready: isCloudProviderReady(readiness.driveConfigured, health.gdrive),
      });
    }
    return list;
  }, [health.gdrive, health.webdav, readiness.driveAvailable, readiness.driveConfigured, readiness.webdavConfigured, t]);

  return (
    <div className="space-y-4">
      <CloudSourceSelect theme={theme} value={source} options={options} onChange={setPicked} />
      <div id={`settings-block-${source}`}>
        {source === 'gdrive'
          ? <GDriveSection theme={theme} gdrive={gdrive} />
          : (
            <WebdavSection
              theme={theme}
              serverUrl={webdav.serverUrl}
              username={webdav.username}
              password={webdav.password}
              message={webdav.message}
              isTesting={webdav.isTesting}
              isSaving={webdav.isSaving}
              isDirty={webdav.isDirty}
              setServerUrl={webdav.setServerUrl}
              setUsername={webdav.setUsername}
              setPassword={webdav.setPassword}
              onSave={webdav.handleSave}
            />
          )}
      </div>
    </div>
  );
}

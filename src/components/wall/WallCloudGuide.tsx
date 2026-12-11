import { useTranslation } from 'react-i18next';
import LibraryEmptyState, { type EmptyStateChoice } from '../library/LibraryEmptyState';

interface WallCloudGuideProps {
  /** Opens the settings sheet on the Google Drive card. */
  onConfigureDrive?: (() => void) | undefined;
  /** Opens the settings sheet on the WebDAV card. */
  onConfigureWebdav?: (() => void) | undefined;
}

/**
 * First page of the cloud library when neither provider is ready: both sources
 * are presented as equal peer choice cards instead of an imbalanced primary/secondary pair.
 */
export default function WallCloudGuide({ onConfigureDrive, onConfigureWebdav }: WallCloudGuideProps) {
  const { t } = useTranslation();
  const choices: EmptyStateChoice[] = [];
  if (onConfigureDrive) {
    choices.push({
      id: 'gdrive',
      icon: 'cloud',
      title: t('cloud.driveName'),
      description: t('cloud.driveDesc'),
      ariaLabel: t('cloud.configureDrive'),
      onClick: onConfigureDrive,
    });
  }
  if (onConfigureWebdav) {
    choices.push({
      id: 'webdav',
      icon: 'dns',
      title: t('cloud.webdavName'),
      description: t('cloud.webdavDesc'),
      ariaLabel: t('cloud.configureWebdav'),
      onClick: onConfigureWebdav,
    });
  }

  return (
    <LibraryEmptyState
      className="wall-welcome wall-cloud-guide"
      testId="wall-cloud-guide"
      icon="cloud"
      eyebrow={t('cloud.guideEyebrow')}
      title={t('cloud.guideTitle')}
      description={t('cloud.guideLead')}
      choices={choices}
    />
  );
}

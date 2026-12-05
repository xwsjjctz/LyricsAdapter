import { useTranslation } from 'react-i18next';

interface WallCloudGuideProps {
  /** Opens the settings sheet on the Google Drive card. */
  onConfigureDrive?: (() => void) | undefined;
  /** Opens the settings sheet on the WebDAV card. */
  onConfigureWebdav?: (() => void) | undefined;
}

/**
 * First page of the cloud library when neither provider is ready: both ways to
 * connect are offered side by side instead of the old WebDAV-only prompt.
 */
export default function WallCloudGuide({ onConfigureDrive, onConfigureWebdav }: WallCloudGuideProps) {
  const { t } = useTranslation();
  return (
    <div className="wall-welcome wall-cloud-guide" data-testid="wall-cloud-guide">
      <p className="wall-welcome__eyebrow">{t('cloud.guideEyebrow')}</p>
      <h1 className="wall-welcome__title">{t('cloud.guideTitle')}</h1>
      <p className="wall-welcome__lead">{t('cloud.guideLead')}</p>
      <div className="wall-welcome__actions">
        {onConfigureDrive && (
          <button type="button" className="wall-float wall-float__button wall-empty-action" onClick={onConfigureDrive}>
            <span className="material-symbols-rounded" aria-hidden="true">cloud</span>
            {t('cloud.configureDrive')}
          </button>
        )}
        {onConfigureWebdav && (
          <button type="button" className="wall-float wall-float__button wall-empty-action" onClick={onConfigureWebdav}>
            <span className="material-symbols-rounded" aria-hidden="true">dns</span>
            {t('cloud.configureWebdav')}
          </button>
        )}
      </div>
    </div>
  );
}

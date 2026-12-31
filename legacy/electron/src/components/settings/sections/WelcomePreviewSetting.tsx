import { useTranslation } from 'react-i18next';
import type { SettingsTheme } from '../shared';
import Button from '../../ui/Button';

/** Tries the empty-library welcome page on an installation that already has songs. */
export default function WelcomePreviewSetting({ onPreview }: { theme: SettingsTheme; onPreview: () => void }) {
  const { t } = useTranslation();
  return (
    <div className="settings-card r-card border bg-[var(--theme-background-card)] border-[var(--theme-border-light)]">
      <div className="settings-row">
        <span className="settings-row__label text-[var(--theme-text-secondary)]">{t('settings.welcomePreview')}</span>
        <Button size="sm" className="flex-shrink-0" onClick={onPreview}>
          {t('settings.welcomePreviewAction')}
        </Button>
      </div>
    </div>
  );
}

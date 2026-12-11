import { useTranslation } from 'react-i18next';
import LibraryEmptyState, { type EmptyStateAction } from '../library/LibraryEmptyState';

interface WallWelcomeProps {
  /** Opens the file picker; absent while importing is unavailable. */
  onImport?: (() => void) | undefined;
  /** Opens the folder picker; absent where folders cannot be imported. */
  onImportFolder?: (() => void) | undefined;
  /** Keeps import buttons visible in disabled state when import is blocked. */
  importDisabled?: boolean | undefined;
}

/**
 * First page of an empty local library: what to do next and the three keys that open the rest.
 * Reused across the poster wall, the traditional list view and the settings welcome preview.
 */
export default function WallWelcome({ onImport, onImportFolder, importDisabled = false }: WallWelcomeProps) {
  const { t } = useTranslation();
  const actions: EmptyStateAction[] = [];
  if (onImport) {
    actions.push({
      label: t('sidebar.importFiles'),
      icon: 'library_add',
      onClick: onImport,
      variant: 'primary',
      disabled: importDisabled,
    });
  }
  if (onImportFolder) {
    actions.push({
      label: t('sidebar.importFolder'),
      icon: 'create_new_folder',
      onClick: onImportFolder,
      variant: 'secondary',
      disabled: importDisabled,
    });
  }

  return (
    <LibraryEmptyState
      className="wall-welcome"
      testId="wall-welcome"
      eyebrow="LyricsAdapter"
      title={t('welcome.title')}
      description={t('welcome.lead')}
      actions={actions}
      showShortcuts
    />
  );
}

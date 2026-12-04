import { useTranslation } from 'react-i18next';

/** Which rows of the shared cloud slot are being shown. */
export type CloudSourceFilterValue = 'all' | 'gdrive' | 'webdav';

interface CloudSourceFilterProps {
  value: CloudSourceFilterValue;
  onChange: (value: CloudSourceFilterValue) => void;
}

const OPTIONS: { id: CloudSourceFilterValue; labelKey: string }[] = [
  { id: 'all', labelKey: 'cloud.filterAll' },
  { id: 'gdrive', labelKey: 'cloud.filterDrive' },
  { id: 'webdav', labelKey: 'cloud.filterWebdav' },
];

/**
 * Lightweight source chips above the cloud library. Rendered only when the
 * slot actually mixes WebDAV and Google Drive rows, so a single-source library
 * keeps its uncluttered look.
 */
export default function CloudSourceFilter({ value, onChange }: CloudSourceFilterProps) {
  const { t } = useTranslation();
  return (
    <div className="cloud-source-filter" role="group" aria-label={t('cloud.filterLabel')}>
      {OPTIONS.map(option => (
        <button
          key={option.id}
          type="button"
          className="cloud-source-filter__pill"
          data-active={value === option.id ? 'true' : undefined}
          aria-pressed={value === option.id}
          onClick={() => onChange(option.id)}
        >
          {t(option.labelKey)}
        </button>
      ))}
    </div>
  );
}

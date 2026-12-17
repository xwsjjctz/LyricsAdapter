import { useTranslation } from 'react-i18next';
import type { MusicPluginCatalogEntry } from '@/shared/musicPlugin';
import type { SettingsTheme } from '../shared';
import Button from '../../ui/Button';
import SettingsMessage from '../SettingsMessage';

interface PluginCatalogProps {
  theme: SettingsTheme;
  /** Official plugins that are not installed yet. */
  catalog: MusicPluginCatalogEntry[];
  loading: boolean;
  /** Why the catalog could not be fetched, if it could not. */
  error: string;
  /** A failed download of that entry. */
  errorFor: (id: string) => string | undefined;
  /** The running operation, if any; only its own button reads "working". */
  busy: string | null;
  available: boolean;
  onRefresh: () => void;
  onDownload: (id: string) => void;
}

export const downloadKey = (id: string) => `download:${id}`;

/** Official plugins still to install; an installed one moves to the list above. */
export default function PluginCatalog({ catalog, loading, error, errorFor, busy, available, onRefresh, onDownload }: PluginCatalogProps) {
  const { t } = useTranslation();
  return (
    <section className="space-y-3">
      <div className="flex items-center justify-between gap-3">
        <h3 className="text-sm font-medium text-[var(--theme-text-primary)]">{t('musicPlugins.available')}</h3>
        <Button size="sm" disabled={loading || !!busy || !available} onClick={onRefresh}>{t('musicPlugins.refresh')}</Button>
      </div>
      {loading && <p className="text-xs" role="status">{t('musicPlugins.loading')}</p>}
      {!loading && error && <SettingsMessage tone="error">{error}</SettingsMessage>}
      {!loading && !error && !catalog.length && <p className="text-xs text-[var(--theme-text-secondary)]">{t('musicPlugins.allInstalled')}</p>}
      {catalog.map(item => (
        <div key={item.id} data-testid={`official-plugin-${item.id}`} className="r-card border p-4 flex items-center justify-between gap-4 bg-[var(--theme-background-card)] border-[var(--theme-border-light)]">
          <div className="min-w-0 text-xs space-y-1">
            <p className="font-medium text-[var(--theme-text-primary)]">{item.name}</p>
            <p className="text-[var(--theme-text-muted)]">
              {t(item.kind === 'lyrics.translation' ? 'musicPlugins.kindTranslation' : 'musicPlugins.kindMusicSource')}
              {' · '}{item.version ? t('musicPlugins.officialVersion', { version: item.version }) : t('musicPlugins.unreleased')}
            </p>
            {item.description && <p className="text-[var(--theme-text-secondary)]">{item.description}</p>}
            {errorFor(item.id) && <SettingsMessage tone="error">{errorFor(item.id)}</SettingsMessage>}
          </div>
          <Button size="sm" disabled={!!busy || !item.version || !available} onClick={() => onDownload(item.id)}>
            {busy === downloadKey(item.id) ? t('musicPlugins.working') : t('musicPlugins.download')}
          </Button>
        </div>
      ))}
    </section>
  );
}

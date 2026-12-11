import { useId } from 'react';
import { useTranslation } from 'react-i18next';
import { getDesktopAPI } from '../../services/desktopAdapter';
import { shortcutManager, type ShortcutAction } from '../../services/shortcuts';

export interface EmptyStateAction {
  label: string;
  icon?: string | undefined;
  onClick: () => void;
  variant?: 'primary' | 'secondary' | undefined;
  disabled?: boolean | undefined;
  busy?: boolean | undefined;
  shortcutCaps?: readonly string[] | undefined;
}

export interface EmptyStateChoice {
  id: string;
  icon: string;
  title: string;
  description: string;
  ariaLabel?: string | undefined;
  onClick: () => void;
  disabled?: boolean | undefined;
}

export interface LibraryEmptyStateProps {
  /** Compact leading icon badge; omit for purely typographic editorial headers. */
  icon?: string | undefined;
  eyebrow?: string | undefined;
  title: string;
  description?: string | undefined;
  /** Primary / secondary action buttons. */
  actions?: readonly EmptyStateAction[] | undefined;
  /** Peer-level clickable choice cards (e.g., Google Drive and 123Pan). */
  choices?: readonly EmptyStateChoice[] | undefined;
  /** Renders the three day-one shortcut rows below a divider. */
  showShortcuts?: boolean | undefined;
  /** Compact centered presentation for lightweight prompts (empty playlist, artist/album filter). */
  compact?: boolean | undefined;
  className?: string | undefined;
  testId?: string | undefined;
}

/** The three keys worth knowing on day one; the command palette lists everything else. */
const DAY_ONE_KEYS: readonly { action: ShortcutAction; labelKey: string }[] = [
  { action: 'toggleCommandPalette', labelKey: 'welcome.palette' },
  { action: 'playPause', labelKey: 'welcome.playPause' },
  { action: 'toggleFocusMode', labelKey: 'welcome.focus' },
];

const MAC_KEYS: Record<string, string> = { CmdOrCtrl: '⌘', Alt: '⌥', Shift: '⇧', Enter: '↩' };
const OTHER_KEYS: Record<string, string> = { CmdOrCtrl: 'Ctrl' };
const COMMON_KEYS: Record<string, string> = { Backquote: '`', Left: '←', Right: '→', Up: '↑', Down: '↓', Escape: 'Esc' };

/** Formats a stored shortcut binding such as `CmdOrCtrl+K` into platform key caps. */
export function formatShortcutCaps(binding: string, mac: boolean, spaceLabel: string): string[] {
  return binding
    .split('+')
    .map(part => (mac ? MAC_KEYS[part] : OTHER_KEYS[part]) ?? COMMON_KEYS[part] ?? (part === 'Space' ? spaceLabel : part));
}

/** Returns key caps for the current user binding of `action`, or empty if unset. */
export function getShortcutCaps(action: ShortcutAction, spaceLabel: string): string[] {
  const binding = shortcutManager.getAllShortcuts()[action]?.currentKey;
  if (!binding) return [];
  const mac = getDesktopAPI()?.platform === 'darwin';
  return formatShortcutCaps(binding, mac, spaceLabel);
}

/**
 * Shared editorial empty state for both the traditional list view and the poster wall.
 * Outer containers (.library-empty-stage / .poster-wall__status) own full-height centering
 * and bottom-bar clearance; this component owns only typography, choices, actions and keys.
 */
export default function LibraryEmptyState({
  icon,
  eyebrow,
  title,
  description,
  actions,
  choices,
  showShortcuts = false,
  compact = false,
  className,
  testId,
}: LibraryEmptyStateProps) {
  const { t } = useTranslation();
  const keysId = useId();

  const keys = showShortcuts
    ? DAY_ONE_KEYS.flatMap(entry => {
      const caps = getShortcutCaps(entry.action, t('welcome.space'));
      return caps.length > 0 ? [{ ...entry, caps }] : [];
    })
    : [];

  const rootClass = [
    'empty-state',
    compact ? 'empty-state--compact' : '',
    className ?? '',
  ].filter(Boolean).join(' ');

  const HeadingTag = compact ? 'p' : 'h1';

  return (
    <div className={rootClass} data-testid={testId}>
      {icon && (
        <span className="empty-state__badge" aria-hidden="true">
          <span className="material-symbols-rounded">{icon}</span>
        </span>
      )}
      {eyebrow && <p className="empty-state__eyebrow">{eyebrow}</p>}
      <HeadingTag className="empty-state__title">{title}</HeadingTag>
      {description && <p className="empty-state__lead">{description}</p>}

      {choices && choices.length > 0 && (
        <div className="empty-state__choices" role="group" aria-label={title}>
          {choices.map(choice => (
            <button
              key={choice.id}
              type="button"
              className="empty-state__choice"
              onClick={choice.onClick}
              disabled={choice.disabled}
              aria-label={choice.ariaLabel}
            >
              <span className="empty-state__choice-icon" aria-hidden="true">
                <span className="material-symbols-rounded">{choice.icon}</span>
              </span>
              <span className="empty-state__choice-body">
                <span className="empty-state__choice-title">{choice.title}</span>
                <span className="empty-state__choice-desc">{choice.description}</span>
              </span>
              <span className="material-symbols-rounded empty-state__choice-arrow" aria-hidden="true">
                chevron_right
              </span>
            </button>
          ))}
        </div>
      )}

      {actions && actions.length > 0 && (
        <div className="empty-state__actions">
          {actions.map((action, index) => {
            const variant = action.variant ?? (index === 0 ? 'primary' : 'secondary');
            const isDisabled = Boolean(action.disabled || action.busy);
            return (
              <button
                key={`${action.label}-${index}`}
                type="button"
                className={`empty-state__btn empty-state__btn--${variant}`}
                onClick={action.onClick}
                disabled={isDisabled}
                aria-busy={action.busy || undefined}
              >
                {action.icon && (
                  <span
                    className={`material-symbols-rounded empty-state__btn-icon${action.busy ? ' empty-state__icon--spin' : ''}`}
                    aria-hidden="true"
                  >
                    {action.icon}
                  </span>
                )}
                <span>{action.label}</span>
                {action.shortcutCaps && action.shortcutCaps.length > 0 && (
                  <span className="empty-state__btn-caps" aria-hidden="true">
                    {action.shortcutCaps.map((cap, capIndex) => <kbd key={capIndex}>{cap}</kbd>)}
                  </span>
                )}
              </button>
            );
          })}
        </div>
      )}

      {keys.length > 0 && (
        <section className="empty-state__keys" aria-labelledby={keysId}>
          <h2 id={keysId} className="empty-state__keys-title">{t('welcome.keysTitle')}</h2>
          <dl>
            {keys.map(entry => (
              <div key={entry.action} className="empty-state__key-row">
                <dt className="empty-state__caps">
                  {entry.caps.map((cap, capIndex) => <kbd key={capIndex}>{cap}</kbd>)}
                </dt>
                <dd>{t(entry.labelKey)}</dd>
              </div>
            ))}
          </dl>
        </section>
      )}
    </div>
  );
}

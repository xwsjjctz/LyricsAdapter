import { useCallback, useEffect, useId, useRef, useState, type KeyboardEvent } from 'react';
import { createPortal } from 'react-dom';
import { useTranslation } from 'react-i18next';
import type { SettingsTheme } from '../shared';
import type { CloudSourceKey } from '../cloudSourceSelection';

/** One cloud provider in the switcher; `ready` draws the green check. */
export interface CloudSourceOption {
  value: CloudSourceKey;
  label: string;
  /** Small brand icon shown before the provider label. */
  iconUrl?: string | undefined;
  /** Stored and reachable, so the provider needs no setup. */
  ready: boolean;
}

interface CloudSourceSelectProps {
  theme: SettingsTheme;
  value: CloudSourceKey;
  options: CloudSourceOption[];
  onChange: (value: CloudSourceKey) => void;
}

interface MenuAnchor {
  left: number;
  top: number;
  width: number;
}

/** Rough menu metrics, used to keep the list on screen (rows are 36px tall). */
const ROW_HEIGHT = 36;
const MENU_PADDING = 12;
const MENU_GAP = 6;
const MIN_MENU_WIDTH = 200;
const VIEWPORT_MARGIN = 8;

/**
 * The cloud source switcher above the provider panels: a labelled trigger that
 * opens a list of providers, each marked with a green check once it is ready.
 * The list is drawn in a portal so the sheet's scrolling list cannot clip it,
 * and it closes on an outside click, Esc, a resize or any scroll.
 */
export default function CloudSourceSelect({ theme, value, options, onChange }: CloudSourceSelectProps) {
  const { t } = useTranslation();
  const { colors, inputStyle } = theme;
  const labelId = useId();
  const listId = useId();
  // Options are keyed by position for `aria-activedescendant`: the listbox keeps the
  // focus while the arrow keys move the active option, as a listbox should.
  const optionId = useCallback((index: number) => `${listId}-option-${index}`, [listId]);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);
  const [activeIndex, setActiveIndex] = useState(0);
  const [anchor, setAnchor] = useState<MenuAnchor | null>(null);

  const selectedIndex = Math.max(0, options.findIndex(option => option.value === value));
  const selected = options[selectedIndex];

  const closeMenu = useCallback((restoreFocus = false) => {
    setOpen(false);
    setAnchor(null);
    if (restoreFocus) triggerRef.current?.focus();
  }, []);

  const positionMenu = useCallback((): MenuAnchor | null => {
    const rect = triggerRef.current?.getBoundingClientRect();
    if (!rect) return null;
    const height = options.length * ROW_HEIGHT + MENU_PADDING;
    const below = rect.bottom + MENU_GAP;
    const fitsBelow = below + height <= window.innerHeight - VIEWPORT_MARGIN;
    const width = Math.max(rect.width, MIN_MENU_WIDTH);
    return {
      left: Math.max(VIEWPORT_MARGIN, Math.min(rect.left, window.innerWidth - width - VIEWPORT_MARGIN)),
      top: fitsBelow ? below : Math.max(VIEWPORT_MARGIN, rect.top - height - MENU_GAP),
      width,
    };
  }, [options.length]);

  // Clicks outside the trigger and the list dismiss it; the list lives in a portal,
  // so the trigger's own container cannot be used to detect that.
  useEffect(() => {
    if (!open) return;
    const handlePointerDown = (event: MouseEvent) => {
      const target = event.target as Node | null;
      if (menuRef.current?.contains(target) || triggerRef.current?.contains(target)) return;
      closeMenu();
    };
    document.addEventListener('mousedown', handlePointerDown, true);
    return () => document.removeEventListener('mousedown', handlePointerDown, true);
  }, [closeMenu, open]);

  // A fixed-position list cannot follow a scrolling sheet, so any movement dismisses it.
  useEffect(() => {
    if (!open) return;
    const dismiss = () => setOpen(false);
    window.addEventListener('resize', dismiss);
    document.addEventListener('scroll', dismiss, true);
    return () => {
      window.removeEventListener('resize', dismiss);
      document.removeEventListener('scroll', dismiss, true);
    };
  }, [open]);

  useEffect(() => {
    if (open) menuRef.current?.focus({ preventScroll: true });
  }, [open]);

  const choose = useCallback((next: CloudSourceKey) => {
    if (next !== value) onChange(next);
    closeMenu(true);
  }, [closeMenu, onChange, value]);

  const openMenu = useCallback(() => {
    const nextAnchor = positionMenu();
    if (!nextAnchor) return;
    setActiveIndex(selectedIndex);
    setAnchor(nextAnchor);
    setOpen(true);
  }, [positionMenu, selectedIndex]);

  const handleTriggerKeyDown = (event: KeyboardEvent<HTMLButtonElement>) => {
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp' || event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      openMenu();
    }
  };

  const handleMenuKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      closeMenu(true);
      return;
    }
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      const delta = event.key === 'ArrowDown' ? 1 : -1;
      setActiveIndex(index => (index + delta + options.length) % options.length);
      return;
    }
    if (event.key === 'Home' || event.key === 'End') {
      event.preventDefault();
      setActiveIndex(event.key === 'Home' ? 0 : options.length - 1);
      return;
    }
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      const option = options[activeIndex];
      if (option) choose(option.value);
    }
  };

  // A single provider is not a choice: name it, keep the check, and skip the menu.
  if (options.length < 2) {
    return (
      <div className="settings-source">
        <span id={labelId} className="settings-source__label" style={{ color: colors.textSecondary }}>
          {t('settingsDialog.cloudSource')}
        </span>
        <div className="settings-source__trigger r-control" style={inputStyle} aria-labelledby={labelId} role="group">
          {selected?.iconUrl && <img src={selected.iconUrl} alt="" className="settings-source__icon" aria-hidden="true" />}
          <span className="settings-source__name">{selected?.label ?? ''}</span>
          {selected?.ready && <span className="material-symbols-rounded settings-source__ready" aria-hidden="true">check_circle</span>}
        </div>
      </div>
    );
  }

  return (
    <div className="settings-source">
      <span id={labelId} className="settings-source__label" style={{ color: colors.textSecondary }}>
        {t('settingsDialog.cloudSource')}
      </span>
      <button
        ref={triggerRef}
        type="button"
        className="settings-source__trigger r-control"
        style={inputStyle}
        role="combobox"
        aria-labelledby={labelId}
        aria-haspopup="listbox"
        aria-expanded={open}
        aria-controls={open ? listId : undefined}
        onClick={() => (open ? closeMenu() : openMenu())}
        onKeyDown={handleTriggerKeyDown}
      >
        {selected?.iconUrl && <img src={selected.iconUrl} alt="" className="settings-source__icon" aria-hidden="true" />}
        <span className="settings-source__name">{selected?.label ?? ''}</span>
        {selected?.ready && <span className="material-symbols-rounded settings-source__ready" aria-hidden="true">check_circle</span>}
        <span className="material-symbols-rounded settings-source__chevron" aria-hidden="true">expand_more</span>
      </button>
      {open && anchor && createPortal(
        <div
          ref={menuRef}
          id={listId}
          className="settings-source__menu"
          role="listbox"
          aria-labelledby={labelId}
          aria-activedescendant={options[activeIndex] ? optionId(activeIndex) : undefined}
          tabIndex={-1}
          style={{ left: anchor.left, top: anchor.top, width: anchor.width }}
          onKeyDown={handleMenuKeyDown}
        >
          {options.map((option, index) => (
            <div
              key={option.value}
              id={optionId(index)}
              role="option"
              aria-selected={option.value === value}
              className="settings-source__option"
              data-active={index === activeIndex ? 'true' : undefined}
              onMouseEnter={() => setActiveIndex(index)}
              onClick={() => choose(option.value)}
            >
              {option.iconUrl && <img src={option.iconUrl} alt="" className="settings-source__icon" aria-hidden="true" />}
              <span className="settings-source__name">{option.label}</span>
              {option.ready && <span className="material-symbols-rounded settings-source__ready" aria-hidden="true">check_circle</span>}
            </div>
          ))}
        </div>,
        document.body,
      )}
    </div>
  );
}

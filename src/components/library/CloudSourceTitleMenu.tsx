import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import type { CloudSourceFilterValue, CloudSourceId } from '../../shared/cloudSources';

export interface CloudSourceMenuModel {
  /** Active filter. */
  value: CloudSourceFilterValue;
  /** Providers that can currently be shown; two or more makes the title switchable. */
  availableSources: readonly CloudSourceId[];
  onSelect: (value: CloudSourceFilterValue) => void;
  /**
   * macOS: opens the real NSMenu at the trigger's window coordinates. When
   * absent, a custom accessible dropdown is rendered instead.
   */
  onOpenNativeMenu?: ((position: { x: number; y: number }) => void) | undefined;
}

interface CloudSourceTitleMenuProps {
  /** The collection title (e.g. "Cloud"); the menu hangs off it. */
  title: string;
  menu: CloudSourceMenuModel;
}

interface MenuOption {
  value: CloudSourceFilterValue;
  label: string;
}

/**
 * The cloud collection title with an optional source switcher.
 *
 * One provider keeps the plain title (a menu with a single entry would be
 * noise); two providers turn it into a menu that filters the shared cloud slot.
 * macOS opens the system radio menu through the main process, everywhere else
 * an accessible in-app dropdown is used (outside click / Esc / arrows / Enter).
 */
export default function CloudSourceTitleMenu({ title, menu }: CloudSourceTitleMenuProps) {
  const { t } = useTranslation();
  const { value, availableSources, onSelect, onOpenNativeMenu } = menu;
  const triggerRef = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);
  const [activeIndex, setActiveIndex] = useState(0);

  const options = useMemo<MenuOption[]>(() => [
    { value: 'all', label: t('cloud.filterAll') },
    ...availableSources.map(source => ({
      value: source as CloudSourceFilterValue,
      label: source === 'gdrive' ? t('cloud.filterDrive') : t('cloud.filterWebdav'),
    })),
  ], [availableSources, t]);

  const switchable = availableSources.length >= 2;

  const closeMenu = useCallback((restoreFocus = false) => {
    setOpen(false);
    if (restoreFocus) triggerRef.current?.focus();
  }, []);

  // Close on any click outside the trigger and the menu.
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

  // Move focus into the menu so the arrow keys work immediately.
  useEffect(() => {
    if (open) menuRef.current?.focus();
  }, [open]);

  const choose = useCallback((next: CloudSourceFilterValue) => {
    if (next !== value) onSelect(next);
    closeMenu(true);
  }, [closeMenu, onSelect, value]);

  const handleTriggerClick = useCallback(() => {
    if (onOpenNativeMenu) {
      const rect = triggerRef.current?.getBoundingClientRect();
      if (rect) onOpenNativeMenu({ x: rect.left, y: rect.bottom });
      return;
    }
    setOpen(current => {
      if (current) return false;
      const selectedIndex = options.findIndex(option => option.value === value);
      setActiveIndex(selectedIndex >= 0 ? selectedIndex : 0);
      return true;
    });
  }, [onOpenNativeMenu, options, value]);

  const handleMenuKeyDown = useCallback((event: React.KeyboardEvent<HTMLDivElement>) => {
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
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      const option = options[activeIndex];
      if (option) choose(option.value);
    }
  }, [activeIndex, choose, closeMenu, options]);

  // A single provider, or a title with nothing to switch between: plain heading.
  if (!switchable) {
    return <h2 className="library-collection-header__title">{title}</h2>;
  }

  return (
    <div className="library-collection-header__title-row">
      <h2 className="library-collection-header__title">
        {title}
        <button
          ref={triggerRef}
          type="button"
          className="library-collection-header__source-toggle"
          aria-label={t('cloud.sourceMenu')}
          aria-haspopup="menu"
          aria-expanded={onOpenNativeMenu ? undefined : open}
          onClick={handleTriggerClick}
        >
          <span className="material-symbols-rounded" aria-hidden="true">expand_more</span>
        </button>
      </h2>
      {open && !onOpenNativeMenu && (
        <div
          ref={menuRef}
          className="cloud-source-menu"
          role="menu"
          aria-label={t('cloud.sourceMenu')}
          tabIndex={-1}
          onKeyDown={handleMenuKeyDown}
        >
          {options.map((option, index) => (
            <button
              key={option.value}
              type="button"
              role="menuitemradio"
              aria-checked={value === option.value}
              className="cloud-source-menu__item"
              data-active={index === activeIndex ? 'true' : undefined}
              onMouseEnter={() => setActiveIndex(index)}
              onClick={() => choose(option.value)}
            >
              <span className="material-symbols-rounded cloud-source-menu__check" aria-hidden="true">
                {value === option.value ? 'check' : ''}
              </span>
              <span>{option.label}</span>
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

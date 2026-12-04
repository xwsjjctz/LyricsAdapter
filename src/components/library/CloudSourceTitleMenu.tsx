import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useTranslation } from 'react-i18next';
import type { CloudSourceFilterValue, CloudSourceId } from '../../shared/cloudSources';

export interface CloudSourceMenuModel {
  /** Active filter. */
  value: CloudSourceFilterValue;
  /** Providers that can currently be shown; at least one makes the title switchable. */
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

interface MenuAnchor {
  left: number;
  top: number;
}

/** Rough menu height (padding + one row per option) used to keep it on screen. */
const ROW_HEIGHT = 34;
const MENU_PADDING = 12;
const MENU_GAP = 6;
const MIN_MENU_WIDTH = 180;
const VIEWPORT_MARGIN = 8;

/**
 * The cloud collection title with a source switcher.
 *
 * Whenever at least one provider is available the title gets a chevron that
 * lists "All" plus the currently available providers (unreachable ones are
 * filtered out upstream). macOS opens the system radio menu through the main
 * process; everywhere else an accessible in-app dropdown is used, rendered in a
 * portal so list overflow, virtualized rows and stacking contexts can never
 * clip it (outside click / Esc / arrows / Enter).
 */
export default function CloudSourceTitleMenu({ title, menu }: CloudSourceTitleMenuProps) {
  const { t } = useTranslation();
  const { value, availableSources, onSelect, onOpenNativeMenu } = menu;
  const triggerRef = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);
  const [activeIndex, setActiveIndex] = useState(0);
  const [anchor, setAnchor] = useState<MenuAnchor | null>(null);

  const options = useMemo<MenuOption[]>(() => [
    { value: 'all', label: t('cloud.filterAll') },
    ...availableSources.map(source => ({
      value: source as CloudSourceFilterValue,
      label: source === 'gdrive' ? t('cloud.filterDrive') : t('cloud.filterWebdav'),
    })),
  ], [availableSources, t]);

  const switchable = availableSources.length >= 1;

  const closeMenu = useCallback((restoreFocus = false) => {
    setOpen(false);
    setAnchor(null);
    if (restoreFocus) triggerRef.current?.focus();
  }, []);

  const positionMenu = useCallback((optionCount: number): MenuAnchor | null => {
    const rect = triggerRef.current?.getBoundingClientRect();
    if (!rect) return null;
    const menuHeight = optionCount * ROW_HEIGHT + MENU_PADDING;
    const below = rect.bottom + MENU_GAP;
    const fitsBelow = below + menuHeight <= window.innerHeight - VIEWPORT_MARGIN;
    const left = Math.max(
      VIEWPORT_MARGIN,
      Math.min(rect.left, window.innerWidth - MIN_MENU_WIDTH - VIEWPORT_MARGIN),
    );
    return {
      left,
      top: fitsBelow ? below : Math.max(VIEWPORT_MARGIN, rect.top - menuHeight - MENU_GAP),
    };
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

  // A fixed-position menu must not drift with the list: close it on any scroll
  // or resize instead of tracking one of many possible scroll containers.
  useEffect(() => {
    if (!open) return;
    const handleDismiss = () => setOpen(false);
    window.addEventListener('resize', handleDismiss);
    document.addEventListener('scroll', handleDismiss, true);
    return () => {
      window.removeEventListener('resize', handleDismiss);
      document.removeEventListener('scroll', handleDismiss, true);
    };
  }, [open]);

  // Move focus into the menu so the arrow keys work immediately.
  useEffect(() => {
    if (open) menuRef.current?.focus({ preventScroll: true });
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
    if (open) {
      closeMenu();
      return;
    }
    const nextAnchor = positionMenu(options.length);
    if (!nextAnchor) return;
    const selectedIndex = options.findIndex(option => option.value === value);
    setActiveIndex(selectedIndex >= 0 ? selectedIndex : 0);
    setAnchor(nextAnchor);
    setOpen(true);
  }, [closeMenu, onOpenNativeMenu, open, options, positionMenu, value]);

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

  // No provider can be shown: keep the plain heading.
  if (!switchable) {
    return <h2 className="library-collection-header__title">{title}</h2>;
  }

  return (
    <div className="library-collection-header__title-row">
      <h2 className="library-collection-header__title">{title}</h2>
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
      {open && !onOpenNativeMenu && anchor && createPortal(
        <div
          ref={menuRef}
          className="cloud-source-menu"
          role="menu"
          aria-label={t('cloud.sourceMenu')}
          tabIndex={-1}
          style={{ left: anchor.left, top: anchor.top }}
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
        </div>,
        document.body,
      )}
    </div>
  );
}

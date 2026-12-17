import { useId, useLayoutEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useTranslation } from 'react-i18next';
import type { PlaylistSwitcherProps } from '../playlist-switcher/types';
import { realCoverUrl, toCoverThumb } from '../../services/covers/coverUrl';
import { getNativeCollectionMenu } from '../../services/nativeContextMenu';
import { nativeCover } from '../palette/nativePaletteState';
import TrackCover from '../TrackCover';

interface Props {
  title: string;
  switcher?: PlaylistSwitcherProps | undefined;
}

// Match the keyboard switcher's CDN URLs so both surfaces share the disk cache.
function menuCover(url?: string): string | undefined {
  return nativeCover(toCoverThumb(realCoverUrl(url), 192)) ?? undefined;
}

/** The menu uses the same browsing intents as the keyboard switcher. */
export default function LibraryCollectionTitle({ title, switcher }: Props) {
  const { t } = useTranslation();
  const menuId = useId();
  const trigger = useRef<HTMLButtonElement>(null);
  const menu = useRef<HTMLDivElement>(null);
  const [surface, setSurface] = useState<'native' | 'web' | null>(null);
  const activeId = switcher?.activeId;
  const latest = useRef(switcher);
  useLayoutEffect(() => {
    latest.current = switcher;
    return () => { latest.current = undefined; };
  }, [switcher]);

  useLayoutEffect(() => {
    const list = menu.current;
    const button = trigger.current;
    if (surface !== 'web' || !list || !button) return;
    const rect = button.getBoundingClientRect();
    list.style.left = Math.max(8, Math.min(rect.left, window.innerWidth - list.offsetWidth - 8)) + 'px';
    list.style.top = rect.bottom + 6 + 'px';
    list.style.maxHeight = Math.min(380, window.innerHeight - rect.bottom - 16) + 'px';
    (list.querySelector<HTMLButtonElement>('[aria-checked="true"]') ?? list.querySelector('button'))?.focus();

    const close = () => setSurface(null);
    const outside = (event: Event) => {
      if (!list.contains(event.target as Node) && !button.contains(event.target as Node)) close();
    };
    document.addEventListener('pointerdown', outside, true);
    document.addEventListener('focusin', outside, true);
    document.addEventListener('scroll', outside, true);
    window.addEventListener('resize', close);
    window.addEventListener('blur', close);
    return () => {
      document.removeEventListener('pointerdown', outside, true);
      document.removeEventListener('focusin', outside, true);
      document.removeEventListener('scroll', outside, true);
      window.removeEventListener('resize', close);
      window.removeEventListener('blur', close);
    };
  }, [surface, activeId]);

  const heading = <h2 className="library-collection-header__title">{title}</h2>;
  if (!switcher?.items.length) return heading;

  const prepareCovers = () => {
    const native = getNativeCollectionMenu(switcher.items.length);
    if (!native?.prepareCovers) return;
    const urls = switcher.items.map(item => menuCover(item.coverUrl)).filter((url): url is string => !!url);
    if (urls.length) void native.prepareCovers(urls).catch(() => {});
  };

  const dismiss = () => {
    setSurface(null);
    trigger.current?.focus({ preventScroll: true });
  };
  const show = async () => {
    const button = trigger.current;
    if (surface || !button) return;
    const native = getNativeCollectionMenu(switcher.items.length);
    if (!native) return setSurface('web');
    const rect = button.getBoundingClientRect();
    setSurface('native');
    let result;
    try {
      result = await native.popup({
        kind: 'collection', activeId: switcher.activeId,
        x: Math.max(0, rect.left), y: Math.max(0, rect.bottom + 6),
        items: switcher.items.map(({ id, name, detail, coverUrl }) => ({ id, name, detail, cover: menuCover(coverUrl) })),
      });
    } catch {
      // A bridge failure falls back to the themed menu for this invocation.
    }
    // The user may have left this view, or a provider refreshed its playlists
    // while the system menu was open. Never run a stale browsing callback.
    const current = latest.current;
    if (!current) return;
    if (current.activeId !== activeId) return setSurface(null);
    if (!result?.ok) return setSurface('web');
    dismiss();
    const choice = result.data;
    if (choice && choice !== activeId) current.items.find(item => item.id === choice)?.run();
  };
  return (
    <div className="library-collection-picker">
      {heading}
      <button ref={trigger} type="button" className="library-collection-picker__toggle"
        aria-label={t('library.switchSource', { source: title })}
        aria-haspopup="menu" aria-expanded={surface !== null} aria-controls={surface === 'web' ? menuId : undefined}
        onPointerEnter={prepareCovers} onFocus={prepareCovers}
        onDoubleClick={event => event.stopPropagation()}
        onClick={() => { if (surface === 'web') dismiss(); else void show(); }}
        onKeyDown={event => {
          if (event.key === ' ' || event.key === 'Enter') event.stopPropagation();
          if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            event.stopPropagation();
            void show();
          }
        }}>
        <span className="material-symbols-rounded" aria-hidden="true">expand_more</span>
      </button>
      {surface === 'web' && createPortal(
        <div ref={menu} id={menuId} role="menu" aria-label={t('playlistSwitcher.label')}
          className="library-track-menu library-collection-menu fixed z-[100] p-1.5 shadow-2xl"
          onKeyDown={event => {
            if (event.key === 'Tab') { dismiss(); return; }
            if (event.metaKey || event.ctrlKey || event.altKey) return;
            event.stopPropagation();
            if (event.key === 'Escape') { event.preventDefault(); dismiss(); return; }
            if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
            event.preventDefault();
            const buttons = Array.from(event.currentTarget.querySelectorAll('button'));
            const index = buttons.indexOf(document.activeElement as HTMLButtonElement);
            const next = event.key === 'Home' ? 0 : event.key === 'End' ? buttons.length - 1
              : (index + (event.key === 'ArrowDown' ? 1 : -1) + buttons.length) % buttons.length;
            buttons[next]?.focus();
          }}>
          {switcher.items.map(item => (
            <button key={item.id} type="button" role="menuitemradio" tabIndex={-1}
              className="library-menu-item" aria-checked={item.id === activeId}
              onClick={() => {
                dismiss();
                if (item.id !== activeId) item.run();
              }}>
              <TrackCover trackId={item.id} fallbackUrl={item.coverUrl} thumbSize={64} className="object-cover" />
              <span className="truncate">{item.name}</span>
              <span className="library-collection-menu__count">{item.detail}</span>
              {item.id === activeId && <span className="material-symbols-rounded" aria-hidden="true">check</span>}
            </button>
          ))}
        </div>,
        document.body,
      )}
    </div>
  );
}

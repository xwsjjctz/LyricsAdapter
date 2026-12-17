import { BrowserWindow, Menu, type MenuItemConstructorOptions } from 'electron';
import { z } from 'zod';
import type { NativeCollectionMenuItem, NativeContextMenuItem } from '../../src/types/nativeContextMenu';
import { PLAYLIST_SWITCHER_MAX_CARDS } from '../../src/types/playlistSwitcher';
import { fail, ok, parsePayload } from './typedResult';
import { handleIpc } from './ipcMainTyped';
import { createCollectionMenuCovers } from './collectionMenuCovers';

const position = z.object({
  x: z.number().finite().min(0).max(100_000),
  y: z.number().finite().min(0).max(100_000),
});
const label = z.string().min(1).max(256);
const trackMenu = position.extend({
  kind: z.literal('track').optional(),
  items: z.array(z.discriminatedUnion('kind', [
    z.object({ kind: z.literal('action'), id: z.string().min(1).max(128), label }),
    z.object({ kind: z.literal('header'), label }),
    z.object({ kind: z.literal('separator') }),
  ])).min(1).max(64),
});
const collectionId = z.string().min(1).max(2048);
const coverUrl = z.string().max(8192).regex(/^(?:https?|cover|app):\/\//i);
const coverUrls = z.array(coverUrl).max(PLAYLIST_SWITCHER_MAX_CARDS);
const collectionMenu = position.extend({
  kind: z.literal('collection'),
  activeId: collectionId,
  items: z.array(z.object({
    id: collectionId, name: z.string().min(1).max(2048), detail: label, cover: coverUrl.optional(),
  })).min(1).max(PLAYLIST_SWITCHER_MAX_CARDS),
});
export const nativeContextMenuSchema = z.union([trackMenu, collectionMenu]);

function toTemplate(items: readonly NativeContextMenuItem[], choose: (id: string) => void): MenuItemConstructorOptions[] {
  return items.map(item => {
    switch (item.kind) {
      case 'separator': return { type: 'separator' };
      case 'header': return { type: 'header', label: item.label };
      case 'action': return { label: item.label, click: () => choose(item.id) };
    }
  });
}

function collectionTemplate(
  items: NativeCollectionMenuItem[], activeId: string, platform: NodeJS.Platform, choose: (id: string) => void,
  covers: ReturnType<typeof createCollectionMenuCovers>,
): MenuItemConstructorOptions[] {
  const entries: MenuItemConstructorOptions[] = [];
  const firstPlaylist = items.findIndex(item => item.id.startsWith('playlist:'));
  items.forEach((item, index) => {
    if (index > 0 && index === firstPlaylist) entries.push({ type: 'separator' });
    // Windows interprets ampersands as menu mnemonics. Keep names literal.
    const text = `${item.name} · ${item.detail}`.replace(/[\0\r\n\t]/g, ' ');
    const icon = covers.iconFor(item.cover);
    entries.push({
      id: item.id,
      ...(icon ? { icon } : {}),
      label: platform === 'win32' ? text.replaceAll('&', '&&') : text,
      // Radio groups split at separators and would check a second item.
      type: 'checkbox',
      checked: item.id === activeId,
      click: () => choose(item.id),
    });
  });
  return entries;
}

/** Resolve the chosen id, or null on dismissal. Only the renderer acts on it. */
export function registerContextMenuHandlers(platform = process.platform): void {
  const covers = createCollectionMenuCovers();
  const supported = () => (platform === 'darwin' || platform === 'win32') && process.env['LYRICS_ADAPTER_DISABLE_NATIVE_GLASS'] !== '1';
  handleIpc('ipc:contextMenu:prepareCovers', (event, payload: unknown) => {
    if (!supported()) return fail('Unsupported platform');
    if (!BrowserWindow.fromWebContents(event.sender) || event.senderFrame !== event.sender.mainFrame) return fail('Invalid window');
    const urls = parsePayload(coverUrls, payload);
    if (!urls.ok) return urls;
    covers.prepare(urls.data);
    return ok(undefined);
  });
  handleIpc('ipc:contextMenu:popup', async (event, payload: unknown) => {
    // Tests that drive the web menu opt out, like the other native surfaces.
    if (!supported()) return fail('Unsupported platform');
    const win = BrowserWindow.fromWebContents(event.sender);
    if (!win || event.senderFrame !== event.sender.mainFrame) return fail('Invalid window');
    const request = parsePayload(nativeContextMenuSchema, payload);
    if (!request.ok) return request;
    const data = request.data;
    if (platform === 'win32' && data.kind !== 'collection') return fail('Unsupported platform');
    const zoom = data.kind === 'collection' ? event.sender.getZoomFactor() : 1;
    if (data.kind === 'collection') covers.prepare(data.items.flatMap(item => item.cover ? [item.cover] : []));
    return new Promise(resolve => {
      let settled = false;
      let stopCovers: (() => void) | undefined;
      const settle = (id: string | null) => {
        if (settled) return;
        settled = true;
        stopCovers?.();
        resolve(ok(id));
      };
      const menu = Menu.buildFromTemplate(data.kind === 'collection'
        ? collectionTemplate(data.items, data.activeId, platform, settle, covers)
        : toTemplate(data.items, settle));
      if (data.kind === 'collection') stopCovers = covers.follow(menu, data.items);
      try {
        menu.popup({
          window: win,
          x: Math.round(data.x * zoom),
          y: Math.round(data.y * zoom),
          // The close callback can run before the item's click; let a click win.
          callback: () => {
            stopCovers?.();
            setTimeout(() => settle(null), 0);
          },
        });
      } catch (error) {
        stopCovers?.();
        throw error;
      }
    });
  });
}

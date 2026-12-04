import { BrowserWindow, Menu } from 'electron';
import { z } from 'zod';
import type { CloudSourceFilterValue } from '../../src/shared/cloudSources';
import { fail, ok, parsePayload } from './typedResult';
import { handleIpc } from './ipcMainTyped';

const label = z.string().min(1).max(64);
const requestSchema = z.object({
  x: z.number().finite().min(0).max(100_000),
  y: z.number().finite().min(0).max(100_000),
  current: z.enum(['all', 'gdrive', 'webdav']),
  labels: z.object({ all: label, gdrive: label, webdav: label }),
});

const MENU_VALUES: readonly CloudSourceFilterValue[] = ['all', 'gdrive', 'webdav'];

/**
 * Native cloud-source menu (macOS): a radio group under the collection title,
 * with the current filter checked. Dismissing it resolves null and leaves the
 * filter untouched; the renderer still owns what a selection means.
 */
export function registerCloudSourceMenuHandlers(platform = process.platform): void {
  handleIpc('ipc:ui:showCloudSourceMenu', async (event, payload: unknown) => {
    // Other platforms use the in-app dropdown; tests opt out like other native surfaces.
    if (platform !== 'darwin' || process.env['LYRICS_ADAPTER_DISABLE_NATIVE_GLASS'] === '1') {
      return fail('Unsupported platform');
    }
    const win = BrowserWindow.fromWebContents(event.sender);
    if (!win || event.senderFrame !== event.sender.mainFrame) return fail('Invalid window');
    const request = parsePayload(requestSchema, payload);
    if (!request.ok) return request;

    const { x, y, current, labels } = request.data;
    return new Promise(resolve => {
      let settled = false;
      const settle = (selected: CloudSourceFilterValue | null) => {
        if (settled) return;
        settled = true;
        resolve(ok({ selected }));
      };
      const menu = Menu.buildFromTemplate(MENU_VALUES.map(value => ({
        label: labels[value],
        type: 'radio' as const,
        checked: value === current,
        click: () => settle(value),
      })));
      menu.popup({
        window: win,
        x: Math.round(x),
        y: Math.round(y),
        // The close callback can run before the item's click; let a click win.
        callback: () => setTimeout(() => settle(null), 0),
      });
    });
  });
}

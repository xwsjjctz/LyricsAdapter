import { mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test';

const repo = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));

test('the poster wall restores the browsing position and hands it to the responsive list', async ({}, testInfo) => {
  const root = await realpath(await mkdtemp(path.join(os.tmpdir(), 'la-wall-scroll-')));
  const isolatedHome = path.join(root, 'home');
  const userData = path.join(root, 'user-data');
  await mkdir(path.join(isolatedHome, '.la'), { recursive: true });
  await mkdir(userData, { recursive: true });
  await writeFile(path.join(isolatedHome, '.la/settings.json'), JSON.stringify({ 'app-language': 'en' }));
  const pcmBytes = 16000;
  const audio = Buffer.alloc(44 + pcmBytes);
  audio.write('RIFF'); audio.writeUInt32LE(audio.length - 8, 4); audio.write('WAVEfmt ', 8);
  audio.writeUInt32LE(16, 16); audio.writeUInt16LE(1, 20); audio.writeUInt16LE(1, 22);
  audio.writeUInt32LE(8000, 24); audio.writeUInt32LE(16000, 28); audio.writeUInt16LE(2, 32);
  audio.writeUInt16LE(16, 34); audio.write('data', 36); audio.writeUInt32LE(pcmBytes, 40);
  const songs = Array.from({ length: 60 }, (_, index) => ({
    id: `scroll-${index}`, title: `Song ${index}`, artist: 'Test Artist', album: 'Test Album',
    duration: 1, audioUrl: '', source: 'local', available: true,
    filePath: path.join(root, `song-${index}.wav`), fileName: `song-${index}.wav`,
  }));
  for (const song of songs) await writeFile(song.filePath, audio);
  // The last song is "playing": a startup locate would scroll to the very end.
  await writeFile(path.join(userData, 'library-index.json'), JSON.stringify({ songs, settings: {
    activeSlotId: 'local', localSlot: { currentTrackIndex: 59, currentTime: 0, volume: 0.5,
      playbackMode: 'order', scrollPosition: 600, filterType: 'default', categorySelection: null },
  } }));
  const env = Object.fromEntries(Object.entries({ ...process.env,
    HOME: isolatedHome, USERPROFILE: isolatedHome, APPDATA: path.join(root, 'app-data'),
    LOCALAPPDATA: path.join(root, 'local-app-data'), XDG_CONFIG_HOME: path.join(root, 'config'),
    XDG_DATA_HOME: path.join(root, 'data'), XDG_CACHE_HOME: path.join(root, 'cache'),
    NODE_ENV: 'test', LYRICS_ADAPTER_E2E_STATIC: '1', LYRICS_ADAPTER_DISABLE_NATIVE_GLASS: '1',
  }).filter((entry): entry is [string, string] => typeof entry[1] === 'string'));
  delete env['ELECTRON_RUN_AS_NODE'];
  let app: ElectronApplication | undefined;
  const launch = async (): Promise<Page> => {
    app = await electron.launch({ cwd: root, args: [
      ...(process.platform === 'linux' ? ['--no-sandbox'] : []), `--user-data-dir=${userData}`, repo,
    ], env });
    const window = await app.firstWindow();
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(w => !w.getParentWindow())?.setSize(1200, 800));
    await expect(window.locator('.wall-tile').first()).toBeVisible();
    return window;
  };
  const wallScroll = (page: Page) => page.locator('.poster-wall').evaluate(node => node.scrollTop);
  try {
    let page = await launch();
    // Opens at the saved offset, and stays there rather than chasing the playing tile.
    await expect.poll(() => wallScroll(page)).toBe(600);
    await page.waitForTimeout(800);
    expect(await wallScroll(page)).toBe(600);

    // Scroll somewhere else; after a restart the wall opens there directly.
    await page.locator('.poster-wall').evaluate(node => { node.scrollTop = 1000; });
    await expect.poll(() => wallScroll(page)).toBe(1000);
    await page.waitForTimeout(600); // Let the offset commit before quitting.
    await app!.close(); app = undefined;

    page = await launch();
    await expect.poll(() => wallScroll(page)).toBe(1000);
    await page.waitForTimeout(800);
    expect(await wallScroll(page)).toBe(1000);

    // Resizing within one column count keeps the same songs in view: tiles scale
    // with the width, so the
    // offset scales with them (around the viewport centre) instead of staying
    // a fixed number of pixels.
    const centreSong = () => page.evaluate(() => {
      const wall = document.querySelector('.poster-wall')!.getBoundingClientRect();
      // Just off the exact centre: tile edges fall on whole cells, and the
      // centre can sit exactly on one.
      return document.elementFromPoint(wall.left + wall.width / 2 + 37, wall.top + wall.height / 2 + 23)
        ?.closest('.wall-tile')?.getAttribute('aria-label') ?? null;
    });
    const before = await centreSong();
    expect(before).not.toBeNull();
    const widthOf = () => page.locator('.poster-wall').evaluate(node => node.clientWidth);
    const oldWidth = await widthOf();
    await app!.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(w => !w.getParentWindow())?.setSize(1120, 800));
    await expect.poll(widthOf).toBeLessThan(oldWidth);
    await page.waitForTimeout(400);
    expect(await centreSong()).toBe(before);
    // The viewport centre (offset + half the height) scales with the width.
    const half = await page.locator('.poster-wall').evaluate(node => node.clientHeight / 2);
    expect(await wallScroll(page)).toBeCloseTo((1000 + half) * (await widthOf()) / oldWidth - half, -1);

    // The wall keeps flying to the rows while the four header covers fan out.
    await page.emulateMedia({ reducedMotion: 'no-preference' });
    await page.keyboard.press('ControlOrMeta+K');
    const input = page.locator('.command-palette__input');
    await expect(input).toBeFocused();
    await page.keyboard.press('Shift+Tab');
    await input.fill('classic list');
    await expect(page.getByRole('option').first()).toContainText('Switch to classic list view');
    await page.keyboard.press('Enter');
    await page.waitForFunction(() => {
      const sleeves = document.querySelectorAll('.library-collection-header__sleeve');
      return sleeves.length === 4 && [...sleeves].every(node => node.getAnimations().length > 0)
        && !!document.querySelector('[inert] .wall-tile');
    });
    await expect(page.locator('.poster-wall')).toHaveCount(0);
    const artist = page.locator('.library-track-header .library-track-artist');
    const album = page.locator('.library-track-header .library-track-album');
    await expect(artist).toBeVisible();
    await expect(album).toBeVisible();
    const picker = page.locator('.library-collection-picker__toggle');
    const sidebar = page.locator('.library-collection-sidebar');
    const local = sidebar.getByRole('button', { name: /Local/ });
    const online = sidebar.getByRole('button', { name: /Online History/ });
    await expect(picker).toBeHidden();
    await expect(sidebar).toBeVisible();
    await expect(local).toHaveAttribute('aria-current', 'true');
    await expect(local.locator('img')).toBeVisible();
    expect(await sidebar.evaluate(node => node.getBoundingClientRect().right))
      .toBeLessThanOrEqual(await page.locator('.library-body').evaluate(node => node.getBoundingClientRect().left));
    const scroll = () => page.locator('.library-track-scroll').evaluate(node => node.scrollTop);
    const offset = await scroll();
    expect(offset).toBeGreaterThan(0);
    await page.screenshot({ path: testInfo.outputPath('list-landscape.png') });

    const resize = (width: number, height: number) => app!.evaluate(({ BrowserWindow }, size) =>
      BrowserWindow.getAllWindows().find(w => !w.getParentWindow())!.setSize(size.width, size.height), { width, height });
    await resize(385, 800);
    // The group clip is disabled during travel. The four outside corners
    // must already be round before the group takes clipping back.
    await page.waitForFunction(() => {
      const images = document.querySelectorAll('.library-body[data-moving-covers] .library-collection-header__sleeve img');
      if (images.length !== 4) return false;
      const progress = images[0]!.getAnimations()[0]?.effect?.getComputedTiming().progress;
      if (progress == null || progress <= 0 || progress >= 1) return false;
      const corners = ['border-top-left-radius', 'border-top-right-radius', 'border-bottom-left-radius', 'border-bottom-right-radius'];
      return [...images].every((image, i) => parseFloat(getComputedStyle(image).getPropertyValue(corners[i]!)) > 0);
    });
    await expect(page.locator('.library-body[data-moving-covers]')).toHaveCount(0);
    await expect(page.locator('.library-track-header .library-track-fields')).toBeHidden();
    await expect(sidebar).toBeHidden();
    await expect(picker).toBeVisible();
    expect(await page.locator('.library-collection-header__title').evaluate(node =>
      parseFloat(getComputedStyle(node).fontSize))).toBeGreaterThanOrEqual(24);
    const positions = await page.locator('.library-collection-header__sleeve').evaluateAll(nodes =>
      nodes.map(node => node.getBoundingClientRect().left));
    expect(positions[0]).toBe(positions[2]);
    expect(positions[1]).toBe(positions[3]);
    expect(await scroll()).toBe(offset);
    await page.screenshot({ path: testInfo.outputPath('list-portrait.png') });
    await picker.click();
    const menu = page.getByRole('menu');
    await expect(menu).toBeInViewport({ ratio: 1 });
    await expect(menu.getByRole('menuitemradio', { checked: true }).locator('img')).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(menu).toHaveCount(0);

    await page.emulateMedia({ reducedMotion: 'reduce' });
    await resize(820, 650);
    await expect(album).toBeVisible();
    await expect(artist).toBeHidden();
    await expect(page.locator('.library-body[data-moving-covers]')).toHaveCount(0);
    expect(await scroll()).toBe(offset);

    // An empty destination must still provide a way back to the local list.
    await expect(picker).toBeHidden();
    await online.click();
    await expect(page.getByTestId('library-online-empty')).toBeVisible();
    await expect(online).toHaveAttribute('aria-current', 'true');
    await local.click();
    await expect(page.locator('.library-track-row').first()).toBeVisible();
    await expect(local).toHaveAttribute('aria-current', 'true');

    // The portrait picker follows a selection made in the landscape sidebar.
    await online.click();
    await expect(online).toHaveAttribute('aria-current', 'true');
    await resize(385, 800);
    await expect(sidebar).toBeHidden();
    await picker.click();
    await expect(page.getByRole('menuitemradio', { checked: true })).toContainText('Online History');
    await page.getByRole('menuitemradio', { name: /Local/ }).click();
    await expect(page.locator('.library-track-row').first()).toBeVisible();
    await expect(page.getByRole('menu')).toHaveCount(0);
  } finally {
    if (app) await app.close();
    await rm(root, { recursive: true, force: true });
  }
});

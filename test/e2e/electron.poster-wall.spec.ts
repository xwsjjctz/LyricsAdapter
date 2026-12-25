import { mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { _electron as electron, expect, test, type ElectronApplication } from '@playwright/test';

const repo = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));

test('poster wall is the home page, plays in place and switches sources from the command palette', async ({}, testInfo) => {
  const root = await realpath(await mkdtemp(path.join(os.tmpdir(), 'la-poster-wall-')));
  const isolatedHome = path.join(root, 'home');
  const userData = path.join(root, 'user-data');
  await mkdir(path.join(isolatedHome, '.la'), { recursive: true });
  await mkdir(userData, { recursive: true });
  await writeFile(path.join(isolatedHome, '.la/settings.json'), JSON.stringify({
    'app-language': 'en', la_focus_glass_expansion: 'true',
  }));
  // 10 s of silence: long enough to pause before the track ends and auto-advances.
  const pcmBytes = 16000 * 10;
  const audio = Buffer.alloc(44 + pcmBytes);
  audio.write('RIFF'); audio.writeUInt32LE(audio.length - 8, 4); audio.write('WAVEfmt ', 8);
  audio.writeUInt32LE(16, 16); audio.writeUInt16LE(1, 20); audio.writeUInt16LE(1, 22);
  audio.writeUInt32LE(8000, 24); audio.writeUInt32LE(16000, 28); audio.writeUInt16LE(2, 32);
  audio.writeUInt16LE(16, 34); audio.write('data', 36); audio.writeUInt32LE(pcmBytes, 40);
  const songs = ['Amber', 'Blue', 'Coral'].map((title, index) => ({
    id: `poster-wall-${index}`, title, artist: 'Test Artist', album: 'Test Album',
    duration: 10, audioUrl: '', source: 'local', available: true,
    filePath: path.join(root, `${title}.wav`), fileName: `${title}.wav`,
  }));
  for (const song of songs) await writeFile(song.filePath, audio);
  await writeFile(path.join(userData, 'library-index.json'), JSON.stringify({ songs, settings: {
    activeSlotId: 'local', localSlot: { currentTrackIndex: -1, currentTime: 0, volume: 0.5,
      playbackMode: 'order', scrollPosition: 0, filterType: 'default', categorySelection: null },
  } }));
  const env = Object.fromEntries(Object.entries({ ...process.env,
    HOME: isolatedHome, USERPROFILE: isolatedHome, APPDATA: path.join(root, 'app-data'),
    LOCALAPPDATA: path.join(root, 'local-app-data'), XDG_CONFIG_HOME: path.join(root, 'config'),
    XDG_DATA_HOME: path.join(root, 'data'), XDG_CACHE_HOME: path.join(root, 'cache'),
    NODE_ENV: 'test', LYRICS_ADAPTER_E2E_STATIC: '1', LYRICS_ADAPTER_DISABLE_NATIVE_GLASS: '1',
  }).filter((entry): entry is [string, string] => typeof entry[1] === 'string'));
  delete env['ELECTRON_RUN_AS_NODE'];
  let app: ElectronApplication | undefined;
  try {
    const errors: string[] = [];
    const launch = async (width = 1200) => {
      app = await electron.launch({ cwd: root, args: [
        ...(process.platform === 'linux' ? ['--no-sandbox'] : []), `--user-data-dir=${userData}`, repo,
      ], env });
      const window = await app.firstWindow();
      window.on('pageerror', error => errors.push(error.message));
      await app.evaluate(({ BrowserWindow }, width) =>
        BrowserWindow.getAllWindows().find(w => !w.getParentWindow())?.setSize(width, 800), width);
      return window;
    };
    let page = await launch();

    // The wall is the home page: no sidebar, toolbar or floating chrome buttons.
    const tiles = page.locator('.wall-tile');
    await expect(tiles).toHaveCount(3);
    // Songs without artwork show the bundled app-icon cover, and it really decodes.
    const covers = tiles.locator('img');
    await expect(covers).toHaveCount(3);
    for (const cover of await covers.all()) {
      await expect(cover).toHaveAttribute('src', /default-cover\.jpg$/);
      await expect.poll(() => cover.evaluate((img: HTMLImageElement) => img.complete && img.naturalWidth)).toBe(512);
    }
    await expect(page.locator('aside')).toHaveCount(0);
    await expect(page.locator('.library-toolbar')).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Back to library' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: /switch music source/ })).toHaveCount(0);
    await expect(tiles.first()).toHaveAttribute('aria-label', 'Amber, Test Artist');

    // Let the view transition settle before measuring; covers have no pop-in.
    const settled = () => expect.poll(() => tiles.evaluateAll(nodes => nodes.every(node =>
      getComputedStyle(node.querySelector('[data-wall-tile-inner]')!).opacity === '1'))).toBe(true);
    await settled();
    await page.waitForTimeout(400);

    // Tiles start flush at the left window edge, with no side padding.
    const edges = await tiles.evaluateAll(nodes => {
      const rects = nodes.map(node => node.getBoundingClientRect());
      return { left: Math.min(...rects.map(r => r.left)), right: Math.max(...rects.map(r => r.right)), width: window.innerWidth };
    });
    expect(edges.left).toBeCloseTo(0, 0);
    expect(edges.right).toBeLessThanOrEqual(edges.width + 0.5);
    // A library shorter than one band is the wall's tail: a large cover first,
    // then small covers to its right, all aligned to the top.
    const rects = await tiles.evaluateAll(nodes => nodes.map(node => {
      const rect = node.getBoundingClientRect();
      return { left: Math.round(rect.left), top: Math.round(rect.top), size: Math.round(rect.height) };
    }));
    expect(new Set(rects.map(rect => rect.top)).size).toBe(1);
    expect(rects[0]!.left).toBe(0);
    expect(rects[0]!.size).toBe(2 * rects[1]!.size);
    expect(rects.slice(1).every(rect => rect.size === rects[1]!.size && rect.left >= rects[0]!.size)).toBe(true);

    // The wall is a song list: playing a tile marks it where it is.
    const coral = page.getByRole('button', { name: 'Coral, Test Artist' });
    const before = await coral.boundingBox();
    await coral.click();
    await expect(page.locator('.wall-tile[aria-current="true"]')).toHaveAttribute('aria-label', 'Coral, Test Artist');
    expect(await coral.boundingBox()).toEqual(before);
    await page.waitForTimeout(1200);
    await page.screenshot({ path: testInfo.outputPath('wall.png') });

    // Regression: the clicked tile keeps focus. Pausing with Space and toggling
    // focus mode with Cmd/Ctrl+Enter must not replay that tile.
    const audioPaused = () => page.locator('audio').evaluate(node => (node as HTMLAudioElement).paused);
    await expect(coral).toBeFocused();
    await expect.poll(audioPaused).toBe(false);
    await page.keyboard.press('Space');
    await expect.poll(audioPaused).toBe(true);
    const focusOverlay = page.locator('.focus-mode-overlay');
    await page.emulateMedia({ reducedMotion: 'no-preference' });
    // Start watching before the shortcut so even a short flight is observable.
    const [flight] = await Promise.all([
      page.waitForFunction(() => {
        const cover = document.querySelector<HTMLElement>('.focus-cover-stage');
        const glass = document.querySelector<HTMLElement>('.focus-expanding-glass');
        const backdrop = document.querySelector<HTMLElement>('.focus-backdrop');
        const title = document.querySelector('.focus-track-meta h1');
        const artist = document.querySelector('.focus-track-meta h1 + p');
        if (!cover || !glass || !backdrop || !title || !artist) return;
        const animations = document.getAnimations().filter(animation => animation.id === 'focus-expansion');
        if (!animations.length) return;
        const times = animations.map(animation => animation.currentTime);
        const seek = (fraction: number) => animations.forEach(animation => {
          animation.currentTime = Number(animation.effect!.getTiming().duration) * fraction;
        });
        seek(0);
        const start = cover.getBoundingClientRect();
        const panel = glass.getBoundingClientRect();
        const albumAlpha = () => Number(getComputedStyle(backdrop).opacity);
        const textBounds = (line: Element) => {
          const range = document.createRange();
          range.selectNodeContents(line);
          return range.getBoundingClientRect();
        };
        const titleStart = textBounds(title);
        const artistStart = textBounds(artist);
        seek(.1);
        const earlyFilter = getComputedStyle(glass).backdropFilter;
        const earlyAlpha = albumAlpha();
        const expanding = glass.getBoundingClientRect().height > panel.height
          && Number(getComputedStyle(glass).opacity) > .5;
        // The same labels should stay visible through the former text swap,
        // travel around the cover together, and grow into their final sizes.
        seek(.22);
        const noBlur = earlyFilter === 'none' && getComputedStyle(glass).backdropFilter === 'none';
        const albumFadesIn = earlyAlpha > 0 && albumAlpha() > earlyAlpha && albumAlpha() < 1;
        seek(.35);
        const labelsVisible = getComputedStyle(title.parentElement!).opacity === '1';
        seek(.5);
        const titleMid = textBounds(title);
        const artistMid = textBounds(artist);
        const belowCover = titleMid.top > cover.getBoundingClientRect().bottom && artistMid.top > titleMid.bottom;
        seek(.6);
        const handedOff = Number(getComputedStyle(glass).opacity) === 0
          && getComputedStyle(glass).backdropFilter === 'none' && albumAlpha() === 1;
        seek(1);
        const end = cover.getBoundingClientRect();
        const labelsTravel = titleStart.left > start.right && artistStart.left > start.right
          && labelsVisible && belowCover
          && titleStart.width < titleMid.width && titleMid.width < textBounds(title).width
          && artistStart.width < artistMid.width && artistMid.width < textBounds(artist).width;
        const finalPanel = glass.getBoundingClientRect();
        const slot = cover.parentElement!.getBoundingClientRect();
        animations.forEach((animation, i) => { animation.currentTime = times[i]!; });
        const bar = document.querySelector('.main-controlbar')!.getBoundingClientRect();
        const origin = document.querySelector('.player-track-cover')!.getBoundingClientRect();
        return {
          fromBar: Math.abs(start.x - origin.x) < 1 && Math.abs(start.y - origin.y) < 1,
          landsInSlot: Math.abs(end.x - slot.x) < .5 && Math.abs(end.y - slot.y) < .5
            && Math.abs(end.width - slot.width) < .5,
          expanding, noBlur, albumFadesIn, handedOff,
          boundedTint: Math.abs(panel.height - bar.height) < 1 && Math.abs(panel.width - bar.width) < 1
            && finalPanel.height > bar.height && finalPanel.height < innerHeight
            && (finalPanel.width * finalPanel.height - bar.width * bar.height) * devicePixelRatio ** 2 <= 481_000,
          labelsTravel, title: title.textContent, artist: artist.textContent,
        };
      }),
      page.keyboard.press('ControlOrMeta+Enter'),
    ]);
    expect(await flight.jsonValue()).toEqual({
      fromBar: true, landsInSlot: true, expanding: true, handedOff: true, boundedTint: true,
      noBlur: true, albumFadesIn: true, labelsTravel: true, title: 'Coral', artist: 'Test Artist',
    });
    await expect(focusOverlay).toHaveAttribute('data-presented', 'true');
    await expect(page.locator('.focus-expanding-glass')).toHaveCount(0);
    expect(await audioPaused()).toBe(true);
    await page.keyboard.press('ControlOrMeta+Enter');
    await expect(focusOverlay).toHaveAttribute('data-presented', 'false');
    await expect(page.locator('.focus-expanding-glass')).toHaveCount(0);
    expect(await page.evaluate(() => document.getAnimations().some(a => a.id === 'focus-expansion'))).toBe(false);
    await expect(page.getByTestId('main-controlbar')).toBeVisible();
    await expect(coral).toHaveCSS('opacity', '1');
    expect(await coral.boundingBox()).toEqual(before);
    expect(await audioPaused()).toBe(true);

    // The wall owns every song action, multi-select included.
    await tiles.first().click({ button: 'right' });
    await expect(page.getByRole('menuitem')).toHaveText(['Edit song information', 'Select multiple songs', 'Remove from library']);
    await page.keyboard.press('Escape');

    // Features mode switches the source: the empty history takes over immediately.
    const paletteInput = page.locator('.command-palette__input');
    await page.keyboard.press('ControlOrMeta+K');
    await expect(paletteInput).toBeFocused();
    await expect(page.getByRole('tab', { name: 'Library', selected: true })).toBeVisible();
    await page.keyboard.press('Tab');
    await expect(page.getByRole('tab', { name: 'Features', selected: true })).toBeVisible();
    await paletteInput.fill('Online History');
    await expect(page.getByRole('option').first()).toContainText('Switch to Online History');
    await page.keyboard.press('Enter');
    await expect(page.locator('.command-palette')).toHaveCount(0);
    await expect(page.getByText('No online history yet')).toBeVisible();
    await expect(tiles).toHaveCount(0);

    // Library mode lists the sources first, so Cmd+K, Enter returns to Local.
    await page.keyboard.press('ControlOrMeta+K');
    await expect(page.getByRole('option').first()).toContainText('Switch to Local');
    await page.keyboard.press('Enter');
    await expect(tiles).toHaveCount(3);
    await settled();

    // Esc closes the palette without side effects.
    await page.keyboard.press('ControlOrMeta+K');
    await page.keyboard.press('Escape');
    await expect(page.locator('.command-palette')).toHaveCount(0);

    // Settings float over the wall as a sheet and close back to it.
    await page.keyboard.press('ControlOrMeta+K');
    await page.keyboard.press('Shift+Tab');
    await paletteInput.fill('settings');
    await page.keyboard.press('Enter');
    await expect(page.locator('.settings-sheet')).toBeVisible();
    await expect(tiles).toHaveCount(3);
    // The sheet is frosted glass over the wall (a minifier once dropped the unprefixed blur).
    const sheet = page.locator('.settings-sheet');
    if (process.platform === 'win32') {
      await expect(sheet).toHaveCSS('backdrop-filter', /url\(.*#glass-/);
      await expect(sheet.locator('filter feGaussianBlur').first()).toHaveAttribute('stdDeviation', '20');
    } else {
      await expect(sheet).toHaveCSS('backdrop-filter', /blur\(/);
    }
    if (process.platform === 'darwin') {
      // Native glass is disabled in this fixture; macOS still matches Cmd+K's web material.
      expect(await page.locator('.settings-sheet').evaluate(node => getComputedStyle(node).backdropFilter)).toBe('blur(32px) saturate(1.7)');
      expect(await page.locator('.settings-sheet-backdrop').evaluate(node => getComputedStyle(node).backgroundColor)).toBe('rgba(0, 0, 0, 0.18)');
    }
    await page.waitForTimeout(400);
    await page.screenshot({ path: testInfo.outputPath('settings-sheet.png') });
    await page.keyboard.press('Escape');
    await expect(page.locator('.settings-sheet')).toHaveCount(0);

    // The wall stays the home page after a restart.
    await app!.close(); app = undefined;
    // The three-song compact wall has both landscape and portrait tiles.
    page = await launch(600);
    await expect(page.locator('.wall-tile')).toHaveCount(3);
    await expect(page.locator('aside')).toHaveCount(0);

    // The classic list stays one palette command away, and the choice is remembered.
    const listRows = page.locator('.library-view .library-track-row');
    const runFeature = async (query: string, title: string, reduced = false) => {
      await page.emulateMedia({ reducedMotion: reduced ? 'reduce' : 'no-preference' });
      await expect(page.locator('html')).toHaveAttribute('data-startup', 'ready');
      await page.keyboard.press('ControlOrMeta+K');
      await expect(page.locator('.command-palette__input')).toBeFocused();
      await page.keyboard.press('Shift+Tab');
      await expect(page.getByRole('tab', { name: 'Features', selected: true })).toBeVisible();
      await page.locator('.command-palette__input').fill(query);
      await expect(page.getByRole('option').first()).toContainText(title);
      // The square artwork zooms independently of the moving rectangular
      // frame. Check both orientations mid-flight in either direction.
      await Promise.all([
        reduced ? Promise.resolve() : page.waitForFunction(() => {
          const tiles = document.querySelectorAll('.wall-tile');
          const art = document.querySelector('.library-track-row__art');
          if (tiles.length < 2 || !art || !document.querySelector('[inert] [data-track-id]')) return false;
          return Array.from(tiles).slice(0, 2).every(tile => {
            const slot = tile.getBoundingClientRect();
            const frame = tile.querySelector('.wall-tile__inner')!.getBoundingClientRect();
            const image = tile.querySelector('.wall-tile__cover')!.getBoundingClientRect();
            const side = Math.min(frame.width, frame.height);
            return side > art.getBoundingClientRect().width + 1 && side < Math.min(slot.width, slot.height) - 1
              && Math.abs(image.width - image.height) < 1
              && image.width > side + 1 && image.width < Math.max(frame.width, frame.height) - 1;
          });
        }),
        page.keyboard.press('Enter'),
      ]);
      await expect(page.locator('.command-palette')).toHaveCount(0);
    };
    await runFeature('classic list', 'Switch to classic list view');
    await expect(listRows).toHaveCount(3);
    await expect(page.locator('.wall-tile')).toHaveCount(0);
    await page.screenshot({ path: testInfo.outputPath('classic-list.png') });
    await app!.close(); app = undefined;
    page = await launch(600);
    await expect(page.locator('.library-view .library-track-row')).toHaveCount(3);
    await runFeature('poster wall view', 'Switch to poster wall view');
    await expect(page.locator('.wall-tile')).toHaveCount(3);
    await expect(page.locator('.library-view')).toHaveCount(0);
    await runFeature('classic list', 'Switch to classic list view', true);
    await expect(page.locator('.library-view .library-track-row')).toHaveCount(3);
    expect(await page.locator('.wall-tile').count()).toBe(0);

    // The same playing row keeps the theme's fill and text through rotation.
    const playing = page.locator('.library-track-row[data-current]');
    await page.locator('.library-track-row').first().click();
    await page.mouse.move(2, 2);
    await expect(playing).toBeVisible();
    const playingColors = () => playing.evaluate(async row => {
      await Promise.allSettled(row.getAnimations().map(animation => animation.finished));
      const color = (selector: string) => getComputedStyle(row.querySelector(selector)!).color;
      return [getComputedStyle(row).backgroundColor, color('.library-track-row__title'),
        color('.library-track-artist'), color('.library-track-album'), color('.library-track-row__time')];
    });
    const portraitColors = await playingColors();
    await app!.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(w => !w.getParentWindow())!.setSize(1200, 800));
    await expect(page.locator('.library-track-header .library-track-artist')).toBeVisible();
    await expect.poll(playingColors).toEqual(portraitColors);
    await playing.hover();
    await expect.poll(playingColors).toEqual(portraitColors);
    expect(errors).toEqual([]);
  } finally {
    if (app) await app.close();
    await rm(root, { recursive: true, force: true });
  }
});

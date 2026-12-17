import { copyFile, mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { test, expect, _electron as electron, type ElectronApplication } from '@playwright/test';

const repoRoot = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));

function silentWav(seconds: number): Buffer {
  const sampleRate = 8_000;
  const dataBytes = seconds * sampleRate * 2;
  const result = Buffer.alloc(44 + dataBytes);
  result.write('RIFF', 0);
  result.writeUInt32LE(36 + dataBytes, 4);
  result.write('WAVEfmt ', 8);
  result.writeUInt32LE(16, 16);
  result.writeUInt16LE(1, 20);
  result.writeUInt16LE(1, 22);
  result.writeUInt32LE(sampleRate, 24);
  result.writeUInt32LE(sampleRate * 2, 28);
  result.writeUInt16LE(2, 32);
  result.writeUInt16LE(16, 34);
  result.write('data', 36);
  result.writeUInt32LE(dataBytes, 40);
  return result;
}

test('AMLL uses the animation budget by default and ignores the retired setting', async ({}, testInfo) => {
  test.setTimeout(100_000);
  const tempRoot = await realpath(await mkdtemp(path.join(os.tmpdir(), 'lyrics-amll-memory-')));
  const isolatedHome = path.join(tempRoot, 'home');
  const userData = path.join(tempRoot, 'user-data');
  const covers = path.join(userData, 'covers');
  await Promise.all([isolatedHome, covers].map(dir => mkdir(dir, { recursive: true })));
  const audioPath = path.join(tempRoot, 'fixture.wav');
  const secondAudioPath = path.join(tempRoot, 'fixture-next.wav');
  const lineTimedAudioPath = path.join(tempRoot, 'fixture-line-timed.wav');
  await Promise.all([audioPath, secondAudioPath, lineTimedAudioPath].map(file => writeFile(file, silentWav(120))));
  const songs = [audioPath, secondAudioPath, lineTimedAudioPath].map((filePath, trackIndex) => ({
    id: `focus-memory-${trackIndex}`,
    filePath,
    title: `AMLL Memory Fixture ${trackIndex}`,
    artist: 'LyricsAdapter', album: 'Memory optimization', duration: 120,
    source: 'local', available: true,
    coverUrl: `cover://focus-memory-${trackIndex}.png`,
    syncedLyrics: Array.from({ length: 40 }, (_, index) => ({
      time: index * 3,
      text: `Line ${index + 1} 沿着夜色听见远方的声音`,
      ...(trackIndex === 2 ? {} : { words: [`Line ${index + 1} `, '沿', '着', '夜', '色', '听', '见', '远', '方', '的', '声', '音'].map((text, word) => ({
        time: index * 3 + word * 0.25, duration: 0.25, text,
      })) }),
    })),
  }));
  await Promise.all(songs.map(song => copyFile(path.join(repoRoot, 'assets', 'app-icon', 'icon.png'), path.join(covers, `${song.id}.png`))));
  await writeFile(path.join(userData, 'library-index.json'), JSON.stringify({
    songs,
    settings: { activeSlotId: 'local', localSlot: {
      currentTrackIndex: 0, currentTime: 0, volume: 0, playbackMode: 'order',
      scrollPosition: 0, filterType: 'default', categorySelection: null,
    } },
  }));
  await writeFile(path.join(userData, 'settings.json'), JSON.stringify({
    la_focus_lyrics_font_size: '36',
    la_focus_lyric_line_spacing: '30',
    la_focus_inactive_lyric_blur: '2',
  }));
  const env: Record<string, string> = Object.fromEntries(Object.entries(process.env)
    .filter((entry): entry is [string, string] => typeof entry[1] === 'string'));
  delete env['ELECTRON_RUN_AS_NODE'];
  Object.assign(env, {
    NODE_ENV: 'test', LYRICS_ADAPTER_E2E_STATIC: '1',
    // Exercise the cross-platform web fallback; native controls have their own
    // real-AppKit interaction and lifetime test in electron.focus-glass.spec.ts.
    LYRICS_ADAPTER_DISABLE_NATIVE_GLASS: '1',
    HOME: isolatedHome, USERPROFILE: isolatedHome,
    APPDATA: path.join(tempRoot, 'app-data'), LOCALAPPDATA: path.join(tempRoot, 'local-app-data'),
    XDG_CONFIG_HOME: path.join(tempRoot, 'config'), XDG_DATA_HOME: path.join(tempRoot, 'data'),
    XDG_CACHE_HOME: path.join(tempRoot, 'cache'),
  });
  let app: ElectronApplication | undefined;
  try {
    app = await electron.launch({ cwd: tempRoot, args: [
      ...(process.platform === 'linux' ? ['--no-sandbox'] : []),
      `--user-data-dir=${userData}`, repoRoot,
    ], env });
    const page = await app.firstWindow();
    const errors: string[] = [];
    page.on('pageerror', error => errors.push(error.message));
    await expect(page).toHaveURL('app://localhost/index.html');
    // The root stays inert under the startup screen, so focus cannot move yet.
    await expect(page.locator('html')).toHaveAttribute('data-startup', 'ready');
    await expect(page.getByText(songs[0]!.title).first()).toBeVisible();
    await expect.poll(() => page.locator('audio').evaluate((audio: HTMLAudioElement) => audio.readyState)).toBeGreaterThanOrEqual(2);
    const focusToggle = page.getByRole('button', { name: /Focus|专注|集中|집중|Fokus|concentré|フォーカス/i }).first();
    const focus = page.locator('.focus-mode-overlay');
    const lyrics = focus.locator('.amll-lyric-player');
    const staticLines = lyrics.locator('[data-focus-amll-static]');
    const activeLines = lyrics.locator('[class*="_lyricLine"][class*="_active"]');
    // Settings is a sheet opened from the command palette; the switches live in its focus tab.
    const runPaletteCommand = async (query: string) => {
      await expect(page.locator('.poster-wall')).toBeVisible();
      await page.keyboard.press('ControlOrMeta+K');
      await expect(page.locator('.command-palette__input')).toBeFocused();
      await page.keyboard.press('Shift+Tab');
      await page.locator('.command-palette__input').fill(query);
      await page.keyboard.press('Enter');
      await expect(page.locator('.command-palette')).toHaveCount(0);
    };
    const openFocusSettings = async () => {
      await runPaletteCommand('settings');
      await expect(page.locator('.settings-sheet')).toBeVisible();
      await page.locator('.settings-sheet__tabs').getByRole('link').nth(3).click();
    };
    const leaveSettings = async () => {
      await page.keyboard.press('Escape');
      await expect(page.locator('.settings-sheet')).toHaveCount(0);
    };
    const memorySwitch = page.locator('[role="switch"][aria-describedby="focus-amll-memory-description"]');
    const fontSwitch = page.locator('[role="switch"][aria-describedby="focus-enhanced-font-description"]');
    const mainLyric = lyrics.locator('[class*="_lyricMainLine"]').first();
    const cdp = await page.context().newCDPSession(page);
    let layerCount = 0;
    cdp.on('LayerTree.layerTreeDidChange', event => { layerCount = event.layers?.length ?? 0; });
    await cdp.send('LayerTree.enable');
    const samples: Array<{ phase: string; animations: number; staticLines: number; activeLines: number; layers: number }> = [];
    const sample = async (phase: string) => {
      const metrics = await lyrics.evaluate(el => ({
        animations: el.getAnimations({ subtree: true }).length,
        staticLines: el.querySelectorAll('[data-focus-amll-static]').length,
        activeLines: el.querySelectorAll('[class*="_lyricLine"][class*="_active"]').length,
        lineGeometry: Array.from(el.querySelectorAll('[class*="_lyricMainLine"]')).slice(0, 6).map(line => {
          const rect = line.getBoundingClientRect();
          return { x: rect.x, y: rect.y, width: rect.width, height: rect.height };
        }),
        activeAnimations: Array.from(el.querySelectorAll('[class*="_lyricLine"][class*="_active"]')).flatMap(line =>
          line.getAnimations({ subtree: true }).map(a => ({ id: a.id, time: a.currentTime, state: a.playState }))),
      }));
      samples.push({ phase, ...metrics, layers: layerCount });
      return metrics;
    };
    await openFocusSettings();
    await expect(memorySwitch).toHaveCount(0);
    if (process.platform === 'win32') {
      await expect(fontSwitch).toHaveAttribute('aria-checked', 'false');
    } else {
      await expect(fontSwitch).toHaveCount(0);
    }
    await leaveSettings();

    // No animation-budget opt-in is needed on a fresh installation.
    await focusToggle.click();
    await expect(lyrics).toHaveCount(1);
    await expect.poll(() => staticLines.count()).toBeGreaterThan(0);
    await expect.poll(() => activeLines.count()).toBeGreaterThan(0);
    await expect(mainLyric).toHaveCSS('font-weight', process.platform === 'darwin' ? '800' : '700');
    if (process.platform !== 'darwin') {
      await expect(mainLyric).toHaveCSS('-webkit-text-stroke-width', '0px');
      await expect(mainLyric).toHaveCSS('font-synthesis', 'none');
    }
    await page.waitForTimeout(2_000);
    await sample('default-paused');
    // The masked viewport already isolates the player. Removing its redundant
    // blend must retain the rendered lyric appearance, including edge fades.
    // Lyric springs can still be settling after the pause: compare only once frames repeat,
    // so a difference below comes from the blend mode and not from motion.
    let optimizedPixels = await lyrics.screenshot();
    await expect.poll(async () => {
      const next = await lyrics.screenshot();
      const settled = next.equals(optimizedPixels);
      optimizedPixels = next;
      return settled;
    }).toBe(true);
    const referenceStyle = await page.addStyleTag({ content:
      '.focus-amll-lyrics > .amll-lyric-player { mix-blend-mode: plus-lighter !important; }',
    });
    let referencePixels: Buffer;
    try {
      referencePixels = await lyrics.screenshot();
    } finally {
      await referenceStyle.evaluate(element => element.parentNode?.removeChild(element));
    }
    const meanPixelDifference = await app.evaluate(({ nativeImage }, images) => {
      const current = nativeImage.createFromBuffer(Buffer.from(images.current, 'base64')).toBitmap();
      const reference = nativeImage.createFromBuffer(Buffer.from(images.reference, 'base64')).toBitmap();
      if (current.length !== reference.length || current.length === 0) return Infinity;
      let difference = 0;
      for (let index = 0; index < current.length; index++) {
        difference += Math.abs(current[index]! - reference[index]!);
      }
      return difference / current.length;
    }, { current: optimizedPixels.toString('base64'), reference: referencePixels.toString('base64') });
    await testInfo.attach('lyrics-normal-blend', { body: optimizedPixels, contentType: 'image/png' });
    await testInfo.attach('lyrics-reference-blend', { body: referencePixels, contentType: 'image/png' });
    // Compositing the player changes glyph antialiasing by a fraction of a level;
    // a missing mask isolation blends the cover and changes whole regions.
    expect(meanPixelDifference, 'Masked lyric appearance changed after removing group blending').toBeLessThan(2);
    await focus.screenshot({ path: testInfo.outputPath('word-timed-lyrics.png') });
    expect(await staticLines.first().evaluate(el => el.getAnimations({ subtree: true })
      .filter(a => a.id === 'float-word' || a.id.startsWith('fade-word-')).length)).toBe(0);

    // Use the actual player intent, audio protocol and media clock, not a mocked RAF.
    await focus.locator('button').filter({ has: page.getByText('play_arrow', { exact: true }) }).click({ force: true });
    await expect.poll(() => page.locator('audio').evaluate((audio: HTMLAudioElement) => audio.currentTime)).toBeGreaterThan(3.3);
    await expect.poll(() => activeLines.count()).toBeGreaterThan(0);
    await sample('optimized-playing');
    expect(await activeLines.evaluateAll(lines => lines.every(line => !line.hasAttribute('data-focus-amll-static')))).toBe(true);
    expect(await activeLines.first().evaluate(el => el.getAnimations({ subtree: true })
      .some(a => a.id.startsWith('fade-word-') && a.playState === 'running'))).toBe(true);

    // Click a previously static upcoming line, then seek backward to one already sung.
    const thirdLine = lyrics.locator('[class*="_lyricLine"]').filter({ hasText: /^Line 3 / }).last();
    await thirdLine.click();
    await expect.poll(() => page.locator('audio').evaluate((audio: HTMLAudioElement) => audio.currentTime)).toBeGreaterThanOrEqual(6);
    await expect(thirdLine).not.toHaveAttribute('data-focus-amll-static');
    await lyrics.evaluate(el => {
      // Dispatch the same delegated lyric click even if the first line is clipped.
      const first = Array.from(el.querySelectorAll('[class*="_lyricLine"]')).find(node => /^Line 1 /.test(node.textContent ?? '') && !node.className.includes('Wrapper'));
      first?.dispatchEvent(new MouseEvent('click', { bubbles: true }));
    });
    await expect.poll(() => page.locator('audio').evaluate((audio: HTMLAudioElement) => audio.currentTime)).toBeLessThan(3);
    expect(await page.locator('audio').evaluate((audio: HTMLAudioElement) => audio.paused)).toBe(false);
    await sample('optimized-after-seeks');

    await focus.locator('button').filter({ has: page.getByText('pause', { exact: true }) }).click({ force: true });
    await expect.poll(() => page.locator('audio').evaluate((audio: HTMLAudioElement) => audio.paused)).toBe(true);
    await lyrics.hover();
    await page.mouse.wheel(0, 500);
    await page.waitForTimeout(3_600);
    await expect.poll(() => staticLines.count()).toBeGreaterThan(0);
    await sample('optimized-after-scroll');
    await focus.locator('button').filter({ has: page.getByText('skip_next', { exact: true }) }).click({ force: true });
    await expect(focus.getByText(songs[1]!.title, { exact: true })).toBeVisible();
    await expect.poll(() => staticLines.count()).toBeGreaterThan(0);
    await sample('optimized-next-track');
    await focusToggle.click();
    await expect(focus).toHaveCount(0);
    await focusToggle.click();
    await expect.poll(() => staticLines.count()).toBeGreaterThan(0);
    await expect.poll(() => activeLines.count()).toBeGreaterThan(0);
    await sample('optimized-remounted');

    // Ordinary LRC balancing inserts <br>s. Resize during playback and sample
    // many frames: those breaks must never acquire the extra word-mask fade.
    const skipNext = focus.locator('button').filter({ has: page.getByText('skip_next', { exact: true }) });
    await expect(skipNext).toBeInViewport({ ratio: 1 });
    await skipNext.click({ force: true });
    await expect(focus.getByText(songs[2]!.title, { exact: true })).toBeVisible();
    for (const width of [1080, 1200]) {
      await app.evaluate(({ BrowserWindow }, nextWidth) => {
        BrowserWindow.getAllWindows().find(w => !w.getParentWindow())!.setSize(nextWidth, 800);
      }, width);
      await expect.poll(() => lyrics.locator('[class*="_lyricMainLine"] br').count()).toBeGreaterThan(0);
      const staysUnfiltered = await lyrics.evaluate(async el => {
        for (let frame = 0; frame < 40; frame++) {
          await new Promise<void>(resolve => requestAnimationFrame(() => resolve()));
          if (el.querySelector('[data-focus-amll-static]')) return false;
          for (const main of el.querySelectorAll<HTMLElement>('[class*="_lyricMainLine"]')) {
            if (getComputedStyle(main).filter !== 'none') return false;
          }
        }
        return true;
      });
      expect(staysUnfiltered).toBe(true);
    }
    await focus.screenshot({ path: testInfo.outputPath('line-timed-lyrics.png') });
    await focus.locator('button').filter({ has: page.getByText('skip_previous', { exact: true }) }).click({ force: true });
    await expect(focus.getByText(songs[1]!.title, { exact: true })).toBeVisible();
    await expect.poll(() => staticLines.count()).toBeGreaterThan(0);

    // Simulate an existing installation whose old experiment was disabled.
    // Persist through the real bridge so this covers the SQLite reload path.
    await focusToggle.click();
    await expect(focus).toHaveCount(0);
    expect(await page.evaluate(async () => {
      const settings = (window as typeof window & {
        electron?: { ipc: { settings: {
          set: (key: string, value: string) => Promise<unknown>;
          getAll: () => Promise<{ ok: true; data: Record<string, string> } | { ok: false; error: string }>;
        } } };
      }).electron?.ipc.settings;
      await settings?.set('la_focus_amll_memory_enabled', 'false');
      const result = await settings?.getAll();
      return result?.ok ? result.data['la_focus_amll_memory_enabled'] : undefined;
    })).toBe('false');
    await page.reload();
    await expect(page.getByText(songs[0]!.title).first()).toBeVisible();
    await focusToggle.click();
    await expect(lyrics).toHaveCount(1);
    await expect.poll(() => staticLines.count()).toBeGreaterThan(0);
    await expect.poll(() => activeLines.count()).toBeGreaterThan(0);
    await sample('retired-setting-ignored');
    if (process.platform === 'win32') {
      await focusToggle.click();
      await openFocusSettings();
      await fontSwitch.click();
      await expect(fontSwitch).toHaveAttribute('aria-checked', 'true');
      await expect.poll(() => app!.evaluate(async ({ BrowserWindow }) => {
        return BrowserWindow.getAllWindows().find(w => !w.getParentWindow())!.webContents.executeJavaScript(
          'window.electron.ipc.settings.getAll().then(result => result.data?.la_focus_enhanced_font_enabled)',
        );
      })).toBe('true');
      await leaveSettings();
      await focusToggle.click();
      await expect(mainLyric).toHaveCSS('font-weight', '800');
      await expect(mainLyric).toHaveCSS('font-synthesis', 'weight');
      await focus.screenshot({ path: testInfo.outputPath('windows-enhanced-font.png') });

      await page.reload();
      await expect(page.getByText(songs[0]!.title).first()).toBeVisible();
      await openFocusSettings();
      await expect(fontSwitch).toHaveAttribute('aria-checked', 'true');
      await fontSwitch.click();
      await expect(fontSwitch).toHaveAttribute('aria-checked', 'false');
      await leaveSettings();
      await focusToggle.click();
      await expect(mainLyric).toHaveCSS('font-weight', '700');
      await expect(mainLyric).toHaveCSS('-webkit-text-stroke-width', '0px');
      await expect(mainLyric).toHaveCSS('font-synthesis', 'none');
      await focus.screenshot({ path: testInfo.outputPath('windows-original-font.png') });
    }
    expect(errors).toEqual([]);
    const samplePath = testInfo.outputPath('animation-budget-samples.json');
    await writeFile(samplePath, JSON.stringify({ samples }, null, 2));
    await testInfo.attach('animation-budget-samples', { path: samplePath, contentType: 'application/json' });
  } finally {
    if (app) {
      const child = app.process();
      const timeout = setTimeout(() => { child.kill('SIGKILL'); }, 5_000);
      try { await app.close(); } finally { clearTimeout(timeout); }
    }
    await rm(tempRoot, { recursive: true, force: true });
  }
});

import { mkdir, mkdtemp, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { seedMemoryLibrary, seedMemoryMetadata } from './memoryFixture';
import { collectTaskbarMemory, type TaskbarMemorySnapshot } from './windowsTaskbarMemory';
import {
  expect,
  test,
  _electron as electron,
  type ElectronApplication,
  type Page,
} from '@playwright/test';

const benchmarkEnabled = process.env['MEMORY_BENCHMARK'] === '1';
const scenario = process.env['MEMORY_BENCHMARK_SCENARIO'] ?? 'focus';
if (!['shell', 'empty', 'focus', 'playback'].includes(scenario)) {
  throw new Error('MEMORY_BENCHMARK_SCENARIO must be "shell", "empty", "focus" or "playback"');
}
const playback = scenario === 'playback';
const withFocus = scenario === 'focus' || playback;
const configuredLyricsRenderer = process.env['MEMORY_BENCHMARK_LYRICS_RENDERER'] ?? (playback ? 'amll' : 'legacy');
if (configuredLyricsRenderer && configuredLyricsRenderer !== 'legacy' && configuredLyricsRenderer !== 'amll') {
  throw new Error('MEMORY_BENCHMARK_LYRICS_RENDERER must be "legacy" or "amll"');
}
const lyricsRenderer: 'legacy' | 'amll' = configuredLyricsRenderer === 'amll' ? 'amll' : 'legacy';
const amllMemoryEnabled = lyricsRenderer === 'amll';
const repoRoot = path.resolve(fileURLToPath(new URL('../../../../', import.meta.url)));

async function readRepoTopLevelDirectories(): Promise<string[]> {
  const entries = await readdir(repoRoot, { withFileTypes: true });
  return entries
    .filter(entry => entry.isDirectory())
    .map(entry => entry.name)
    .sort((left, right) => left.localeCompare(right));
}

async function assertRepoTopLevelDirectoriesUnchanged(before: readonly string[]): Promise<void> {
  const beforeSet = new Set(before);
  const added = (await readRepoTopLevelDirectories()).filter(name => !beforeSet.has(name));
  expect(
    added,
    'Electron E2E must not create top-level directories in the repository. '
      + 'Unexpected directories are reported but never deleted because another process may own them.',
  ).toEqual([]);
}

const inheritedEnv = Object.fromEntries(
  Object.entries(process.env).filter(
    (entry): entry is [string, string] => typeof entry[1] === 'string',
  ),
);

interface RendererMetrics {
  jsHeapUsedBytes: number | null;
  jsHeapTotalBytes: number | null;
  jsHeapLimitBytes: number | null;
  domNodeCount: number;
  imageCount: number;
  wallTiles: number;
  windowHidden: boolean;
  playingTime: number | null;
  canvasCount: number;
  canvasBackingBytesEstimate: number;
  viewport: {
    innerWidth: number;
    innerHeight: number;
    outerWidth: number;
    outerHeight: number;
    devicePixelRatio: number;
  };
}

interface ProcessMemoryMetric {
  pid: number;
  type: string;
  name: string | null;
  serviceName: string | null;
  workingSetKb: number;
  peakWorkingSetKb: number;
  privateBytesKb: number | null;
  cpuPercent: number;
}

interface SystemMemoryMetrics {
  total: number;
  free: number;
  swapTotal?: number;
  swapFree?: number;
  fileBacked?: number;
  purgeable?: number;
}

interface BrowserProcessMemoryMetrics {
  private: number;
  residentSet?: number;
  shared: number;
}

interface MemorySample {
  taskbar: TaskbarMemorySnapshot;
  capturedAt: string;
  elapsedMs: number;
  systemMemoryKb: SystemMemoryMetrics;
  browserProcessMemoryKb: BrowserProcessMemoryMetrics;
  processes: ProcessMemoryMetric[];
  totals: {
    processCount: number;
    workingSetKb: number;
    peakWorkingSetKb: number;
    privateBytesKb: number | null;
    privateBytesProcessCount: number;
  };
  renderer: RendererMetrics;
}

interface PhaseResult {
  phase: string;
  samples: MemorySample[];
  median: {
    taskbarPrivateMb: number | null;
    taskbarPrivateWorkingSetMb: number | null;
    totalWithTaskbarPrivateMb: number | null;
    workingSetMb: number;
    privateBytesMb: number | null;
    browserPrivateMb: number | null;
    rendererJsHeapMb: number | null;
    canvasBackingMbEstimate: number;
    processCount: number;
    processGroups: Array<{
      group: string;
      workingSetMb: number;
      privateBytesMb: number | null;
    }>;
  };
}

function readPositiveInteger(name: string, fallback: number, maximum: number): number {
  const parsed = Number.parseInt(process.env[name] ?? '', 10);
  return Number.isFinite(parsed) && parsed > 0 ? Math.min(parsed, maximum) : fallback;
}

function median(values: number[]): number {
  const sorted = [...values].sort((left, right) => left - right);
  const middle = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 0) {
    return (sorted[middle - 1]! + sorted[middle]!) / 2;
  }
  return sorted[middle]!;
}

function kbToMb(value: number): number {
  return Math.round((value / 1024) * 100) / 100;
}

function bytesToMb(value: number): number {
  return Math.round((value / 1024 / 1024) * 100) / 100;
}

function nullableMedian(values: Array<number | null>): number | null {
  const present = values.filter((value): value is number => value !== null);
  return present.length > 0 ? median(present) : null;
}

function summarizePhase(phase: string, samples: MemorySample[]): PhaseResult {
  const privateBytesKb = nullableMedian(samples.map(sample => sample.totals.privateBytesKb));
  const browserPrivateKb = nullableMedian(samples.map(sample => (
    typeof sample.browserProcessMemoryKb.private === 'number'
      ? sample.browserProcessMemoryKb.private
      : null
  )));
  const rendererJsHeapBytes = nullableMedian(samples.map(sample => sample.renderer.jsHeapUsedBytes));
  const processGroupNames = Array.from(new Set(samples.flatMap(sample =>
    sample.processes.map(metric => [
      metric.type,
      metric.serviceName ?? metric.name,
    ].filter(Boolean).join(':')),
  ))).sort();
  const processGroups = processGroupNames.map(group => {
    const groupSamples = samples.map(sample => {
      const metrics = sample.processes.filter(metric => [
        metric.type,
        metric.serviceName ?? metric.name,
      ].filter(Boolean).join(':') === group);
      const privateValues = metrics
        .map(metric => metric.privateBytesKb)
        .filter((value): value is number => value !== null);
      return {
        workingSetKb: metrics.reduce((total, metric) => total + metric.workingSetKb, 0),
        privateBytesKb: privateValues.length > 0
          ? privateValues.reduce((total, value) => total + value, 0)
          : null,
      };
    });
    const privateMedianKb = nullableMedian(groupSamples.map(sample => sample.privateBytesKb));
    return {
      group,
      workingSetMb: kbToMb(median(groupSamples.map(sample => sample.workingSetKb))),
      privateBytesMb: privateMedianKb === null ? null : kbToMb(privateMedianKb),
    };
  });

  return {
    phase,
    samples,
    median: {
      taskbarPrivateMb: nullableMedian(samples.map(sample => sample.taskbar.status === 'available'
        ? bytesToMb(sample.taskbar.processes.reduce((total, metric) => total + metric.privateBytes, 0)) : null)),
      taskbarPrivateWorkingSetMb: nullableMedian(samples.map(sample => sample.taskbar.status === 'available'
        && sample.taskbar.processes.every(metric => metric.privateWorkingSetBytes !== null)
        ? bytesToMb(sample.taskbar.processes.reduce((total, metric) => total + (metric.privateWorkingSetBytes ?? 0), 0)) : null)),
      totalWithTaskbarPrivateMb: nullableMedian(samples.map(sample => sample.taskbar.status === 'available'
        && sample.totals.privateBytesKb !== null
        ? bytesToMb(sample.totals.privateBytesKb * 1024
          + sample.taskbar.processes.reduce((total, metric) => total + metric.privateBytes, 0)) : null)),
      workingSetMb: kbToMb(median(samples.map(sample => sample.totals.workingSetKb))),
      privateBytesMb: privateBytesKb === null ? null : kbToMb(privateBytesKb),
      browserPrivateMb: browserPrivateKb === null ? null : kbToMb(browserPrivateKb),
      rendererJsHeapMb: rendererJsHeapBytes === null ? null : bytesToMb(rendererJsHeapBytes),
      canvasBackingMbEstimate: bytesToMb(median(
        samples.map(sample => sample.renderer.canvasBackingBytesEstimate),
      )),
      processCount: median(samples.map(sample => sample.totals.processCount)),
      processGroups,
    },
  };
}

async function closeElectronApp(electronApp: ElectronApplication | undefined): Promise<void> {
  if (!electronApp) return;

  const electronProcess = electronApp.process();
  // A warm-cache run reopens the same profile. Wait for the single-instance
  // lock to be released, not just for the debugging connection to close.
  const exited = new Promise<void>(resolve => {
    if (electronProcess.exitCode !== null || electronProcess.signalCode !== null) resolve();
    else electronProcess.once('exit', () => resolve());
  });
  let forceCloseTimer: ReturnType<typeof setTimeout> | undefined;
  await Promise.race([
    electronApp.close().catch(() => undefined).then(() => exited),
    new Promise<void>((resolve) => {
      forceCloseTimer = setTimeout(() => {
        electronProcess.kill('SIGKILL');
        resolve();
      }, 5_000);
    }),
  ]).finally(() => {
    if (forceCloseTimer) clearTimeout(forceCloseTimer);
  });
}

async function collectMemorySample(
  electronApp: ElectronApplication,
  page: Page,
  startedAt: number,
): Promise<MemorySample> {
  const [mainMetrics, renderer] = await Promise.all([
    electronApp.evaluate(async ({ app }) => {
      const browserProcessMemory = await process.getProcessMemoryInfo();
      return {
        browserPid: process.pid,
        systemMemory: process.getSystemMemoryInfo(),
        browserProcessMemory,
        processes: app.getAppMetrics().map(metric => ({
          pid: metric.pid,
          type: metric.type,
          name: metric.name ?? null,
          serviceName: metric.serviceName ?? null,
          workingSetKb: metric.memory.workingSetSize,
          peakWorkingSetKb: metric.memory.peakWorkingSetSize,
          privateBytesKb: metric.memory.privateBytes ?? null,
          cpuPercent: metric.cpu.percentCPUUsage,
        })),
      };
    }),
    page.evaluate((): RendererMetrics => {
      const chromiumPerformance = performance as Performance & {
        memory?: {
          usedJSHeapSize: number;
          totalJSHeapSize: number;
          jsHeapSizeLimit: number;
        };
      };
      const memory = chromiumPerformance.memory;
      const canvases = Array.from(document.querySelectorAll('canvas'));
      const audio = document.querySelector('audio');
      return {
        jsHeapUsedBytes: memory?.usedJSHeapSize ?? null,
        jsHeapTotalBytes: memory?.totalJSHeapSize ?? null,
        jsHeapLimitBytes: memory?.jsHeapSizeLimit ?? null,
        domNodeCount: document.getElementsByTagName('*').length,
        imageCount: document.images.length,
        wallTiles: document.querySelectorAll('.wall-tile').length,
        windowHidden: document.documentElement.hasAttribute('data-window-hidden'),
        playingTime: audio && !audio.paused ? audio.currentTime : null,
        canvasCount: canvases.length,
        // Canvas RGBA backing storage is at least four bytes per pixel. GPU
        // textures and compositor copies are intentionally not guessed here.
        canvasBackingBytesEstimate: canvases.reduce(
          (total, canvas) => total + canvas.width * canvas.height * 4,
          0,
        ),
        viewport: {
          innerWidth: window.innerWidth,
          innerHeight: window.innerHeight,
          outerWidth: window.outerWidth,
          outerHeight: window.outerHeight,
          devicePixelRatio: window.devicePixelRatio,
        },
      };
    }),
  ]);
  // Read the OS PID inside Electron: launch wrappers can have a different PID.
  const taskbar = await collectTaskbarMemory(mainMetrics.browserPid);

  const privateValues = mainMetrics.processes
    .map(metric => metric.privateBytesKb)
    .filter((value): value is number => value !== null);

  return {
    taskbar,
    capturedAt: new Date().toISOString(),
    elapsedMs: Date.now() - startedAt,
    systemMemoryKb: mainMetrics.systemMemory,
    browserProcessMemoryKb: mainMetrics.browserProcessMemory,
    processes: mainMetrics.processes,
    totals: {
      processCount: mainMetrics.processes.length,
      workingSetKb: mainMetrics.processes.reduce(
        (total, metric) => total + metric.workingSetKb,
        0,
      ),
      peakWorkingSetKb: mainMetrics.processes.reduce(
        (total, metric) => total + metric.peakWorkingSetKb,
        0,
      ),
      privateBytesKb: privateValues.length > 0
        ? privateValues.reduce((total, value) => total + value, 0)
        : null,
      privateBytesProcessCount: privateValues.length,
    },
    renderer,
  };
}

async function profilePlayback(
  app: ElectronApplication, page: Page, capture: (phase: string) => Promise<void>,
): Promise<void> {
  await page.keyboard.press('Space');
  await expect.poll(() => page.evaluate(() => document.querySelector('audio')?.currentTime ?? 0)).toBeGreaterThan(0.5);
  await capture('playing');

  const wall = page.locator('.poster-wall');
  const offset = await wall.evaluate(node => {
    node.scrollTop = (node.scrollHeight - node.clientHeight) / 2;
    return node.scrollTop;
  });
  if (offset > 0) await capture('playing-wall-middle');

  const win = await app.browserWindow(page);
  await win.evaluate(window => window.minimize());
  await expect.poll(() => page.evaluate(() => document.documentElement.hasAttribute('data-window-hidden'))).toBe(true);
  await page.waitForTimeout(5_000);
  await capture('playing-hidden');
  await win.evaluate(window => window.restore());
  await expect(page.locator('html')).not.toHaveAttribute('data-window-hidden');
  await expect(wall.locator('.wall-tile').first()).toBeVisible();
  await expect.poll(() => wall.evaluate(node => node.scrollTop)).toBeCloseTo(offset, 0);
  await capture('playing-restored');
}

test.describe('cross-platform Electron memory benchmark', () => {
  test.skip(!benchmarkEnabled, 'Run explicitly with npm run test:memory');

  test(`profiles ${scenario} memory`, async ({}, testInfo) => {
    test.setTimeout(300_000);

    const repoTopLevelDirectoriesBefore = await readRepoTopLevelDirectories();
    const cycles = withFocus ? readPositiveInteger('MEMORY_BENCHMARK_CYCLES', 3, 20) : 0;
    const lyricLineCount = withFocus ? readPositiveInteger('MEMORY_BENCHMARK_LYRIC_LINES', playback ? 40 : 3, 300) : 0;
    const trackCount = playback ? readPositiveInteger('MEMORY_BENCHMARK_LIBRARY_TRACKS', 1_000, 10_000)
      : withFocus ? 1 : 0;
    const cachedTracks = playback && process.env['MEMORY_BENCHMARK_WARM_CACHE'] === '1' ? Math.min(trackCount, 1_000) : 0;
    const settleMs = readPositiveInteger('MEMORY_BENCHMARK_SETTLE_MS', 2_000, 30_000);
    const recoveryMs = readPositiveInteger('MEMORY_BENCHMARK_RECOVERY_MS', 30_000, 60_000);
    const samplesPerPhase = readPositiveInteger('MEMORY_BENCHMARK_SAMPLES', 3, 20);
    const sampleIntervalMs = readPositiveInteger('MEMORY_BENCHMARK_SAMPLE_INTERVAL_MS', 350, 5_000);
    const tempRoot = await realpath(await mkdtemp(path.join(os.tmpdir(), 'lyrics-adapter-memory-')));
    const isolatedHome = path.join(tempRoot, 'home');
    const dirs = {
      userData: path.join(tempRoot, 'user-data'),
      appData: path.join(tempRoot, 'app-data'),
      localAppData: path.join(tempRoot, 'local-app-data'),
      xdgConfig: path.join(tempRoot, 'xdg-config'),
      xdgData: path.join(tempRoot, 'xdg-data'),
      xdgCache: path.join(tempRoot, 'xdg-cache'),
    };

    const launchEnv: Record<string, string> = {
      ...inheritedEnv,
      NODE_ENV: 'test',
      LYRICS_ADAPTER_E2E_STATIC: '1',
      HOME: isolatedHome,
      USERPROFILE: isolatedHome,
      APPDATA: dirs.appData,
      LOCALAPPDATA: dirs.localAppData,
      XDG_CONFIG_HOME: dirs.xdgConfig,
      XDG_DATA_HOME: dirs.xdgData,
      XDG_CACHE_HOME: dirs.xdgCache,
    };
    delete launchEnv['ELECTRON_RUN_AS_NODE'];

    const launch = () => electron.launch({
      cwd: tempRoot,
      args: [
        ...(process.platform === 'linux' ? ['--no-sandbox'] : []),
        `--user-data-dir=${dirs.userData}`,
        scenario === 'shell' ? path.join(repoRoot, 'legacy/electron/test/e2e/fixtures/memory-shell.cjs') : repoRoot,
      ],
      env: launchEnv,
    });
    let startedAt: number;
    const phases: PhaseResult[] = [];
    let electronApp: ElectronApplication | undefined;
    let page: Page | undefined;

    const capturePhase = async (phase: string): Promise<void> => {
      if (!electronApp || !page) throw new Error('Electron benchmark is not running');
      const checkPlaying = playback && phase !== 'idle-baseline';
      const before = checkPlaying ? await page.evaluate(() => document.querySelector('audio')?.currentTime ?? 0) : 0;
      await page.waitForTimeout(settleMs);
      const samples: MemorySample[] = [];
      for (let sampleIndex = 0; sampleIndex < samplesPerPhase; sampleIndex++) {
        samples.push(await collectMemorySample(electronApp, page, startedAt));
        if (sampleIndex < samplesPerPhase - 1) await page.waitForTimeout(sampleIntervalMs);
      }
      if (checkPlaying) {
        expect(samples.at(-1)?.renderer.playingTime ?? 0, `Audio clock stalled: ${phase}`).toBeGreaterThan(before);
        expect(samples.every(sample => sample.renderer.windowHidden === (phase === 'playing-hidden')),
          `Unexpected window visibility: ${phase}`).toBe(true);
      }
      phases.push(summarizePhase(phase, samples));
    };

    try {
      await Promise.all([isolatedHome, ...Object.values(dirs)]
        .map(directory => mkdir(directory, { recursive: true })));
      if (withFocus) {
        const settings = path.join(isolatedHome, '.la');
        await mkdir(settings, { recursive: true });
        await writeFile(path.join(settings, 'settings.json'), JSON.stringify({
          la_focus_amll_lyrics_enabled: String(lyricsRenderer === 'amll'),
        }));
        await seedMemoryLibrary(dirs.userData, lyricLineCount, trackCount, playback);
      }

      if (cachedTracks) {
        const seedApp = await launch();
        try {
          const seedPage = await seedApp.firstWindow();
          await expect(seedPage.locator('html')).toHaveAttribute('data-startup', 'ready');
          await seedMemoryMetadata(seedPage, cachedTracks);
        } finally {
          await closeElectronApp(seedApp);
        }
      }

      startedAt = Date.now();
      electronApp = await launch();
      page = await electronApp.firstWindow();
      if (scenario === 'shell') {
        await expect(page).toHaveURL('about:blank');
      } else {
        await expect(page).toHaveURL('app://localhost/index.html');
        await expect(page.locator('html')).toHaveAttribute('data-startup', 'ready');
        if (withFocus) await expect(page.locator('.wall-tile').first()).toBeVisible();
      }
      await capturePhase('idle-baseline');
      if (playback) await profilePlayback(electronApp, page, capturePhase);

      const focusBaseline = phases.at(-1)!;
      const focusOverlay = page.locator('.focus-mode-overlay');
      for (let cycle = 1; cycle <= cycles; cycle++) {
        await page.keyboard.press('ControlOrMeta+Enter');
        await expect(focusOverlay).toBeVisible();
        await expect(focusOverlay.locator('canvas')).toHaveCount(1, { timeout: 10_000 });
        const activeLyrics = lyricsRenderer === 'amll'
          ? focusOverlay.locator('.amll-lyric-player')
          : focusOverlay.getByTestId('focus-legacy-lyrics');
        const inactiveLyrics = lyricsRenderer === 'amll'
          ? focusOverlay.getByTestId('focus-legacy-lyrics')
          : focusOverlay.locator('.amll-lyric-player');
        await expect(activeLyrics).toHaveCount(1, { timeout: 10_000 });
        await expect(inactiveLyrics).toHaveCount(0);
        if (lyricsRenderer === 'amll' && lyricLineCount > 1) {
          await expect.poll(() => activeLyrics.locator('[data-focus-amll-static]').count()).toBeGreaterThan(0);
        }
        await capturePhase(`focus-${cycle}`);

        await page.keyboard.press('ControlOrMeta+Enter');
        await expect(focusOverlay).toHaveCount(0, { timeout: 5_000 });
        await capturePhase(`post-focus-${cycle}`);
      }

      if (withFocus) {
        await page.waitForTimeout(recoveryMs);
        await capturePhase('post-focus-recovery');
      }

      const runtime = await electronApp.evaluate(({ app }) => ({
        appVersion: app.getVersion(),
        electron: process.versions.electron ?? 'unknown',
        chrome: process.versions.chrome ?? 'unknown',
        node: process.versions.node,
      }));
      const platform = {
        os: process.platform,
        release: os.release(),
        version: os.version(),
        arch: process.arch,
        cpuModel: os.cpus()[0]?.model ?? 'unknown',
        logicalCpuCount: os.cpus().length,
        totalSystemMemoryMb: Math.round(os.totalmem() / 1024 / 1024),
      };
      const primaryMetric = platform.os === 'win32' ? 'privateBytesMb' : 'workingSetMb';
      const focusPhases = phases.filter(phase => phase.phase.startsWith('focus-'));
      const postFocusPhases = phases.filter(phase => /^post-focus-\d+$/.test(phase.phase));
      const readPrimary = (phase: PhaseResult): number => (
        primaryMetric === 'privateBytesMb'
          ? phase.median.privateBytesMb ?? phase.median.workingSetMb
          : phase.median.workingSetMb
      );
      const baselinePrimary = readPrimary(focusBaseline);
      const report = {
        schemaVersion: 2,
        generatedAt: new Date().toISOString(),
        platform,
        runtime,
        configuration: {
          scenario,
          trackCount,
          cachedTracks,
          cycles,
          settleMs,
          recoveryMs,
          samplesPerPhase,
          sampleIntervalMs,
          lyricsRenderer: withFocus ? lyricsRenderer : null,
          amllMemoryEnabled: withFocus && amllMemoryEnabled,
          lyricLineCount,
        },
        measurementNotes: [
          'Electron totals exclude TaskbarHost; taskbar and totalWithTaskbar metrics report its Windows cost separately. Unavailable native measurements are null, never zero.',
          'Taskbar private working set and private commit are different metrics; only private commit is added to Electron privateBytes.',
          'Electron app.getAppMetrics() values and process.getProcessMemoryInfo() values are reported in KiB.',
          'privateBytes is available for every process only on Windows; workingSet is retained for cross-platform inspection.',
          'macOS memory compression and platform-specific process accounting make raw Task Manager and Activity Monitor totals non-equivalent.',
          'Canvas backing bytes estimate excludes GPU textures, compositor surfaces, image decode buffers, and driver allocations.',
          'This benchmark detects trends and regressions; it intentionally has no universal pass/fail MB threshold.',
        ],
        analysis: {
          primaryMetric,
          baselinePhase: focusBaseline.phase,
          baselineMb: baselinePrimary,
          recoveryRetentionMb: withFocus ? Math.round((readPrimary(phases.at(-1)!) - baselinePrimary) * 100) / 100 : null,
          focusDeltaMbByCycle: focusPhases.map(phase =>
            Math.round((readPrimary(phase) - baselinePrimary) * 100) / 100),
          postFocusRetentionMbByCycle: postFocusPhases.map(phase =>
            Math.round((readPrimary(phase) - baselinePrimary) * 100) / 100),
        },
        phases,
      };

      const reportDirectory = testInfo.outputPath('memory');
      await mkdir(reportDirectory, { recursive: true });
      const safeTimestamp = report.generatedAt.replace(/[:.]/g, '-');
      const label = [
        scenario === 'focus' ? '' : scenario,
        cachedTracks ? 'warm' : '',
        withFocus ? lyricsRenderer : '',
        withFocus && amllMemoryEnabled ? 'optimized' : '',
      ].filter(Boolean).join('-');
      const reportPath = path.join(reportDirectory, `memory-${label}-${platform.os}-${platform.arch}-${safeTimestamp}.json`);
      const reportBody = `${JSON.stringify(report, null, 2)}\n`;
      await writeFile(reportPath, reportBody);
      await testInfo.attach('cross-platform-memory-report', {
        body: Buffer.from(reportBody),
        contentType: 'application/json',
      });

      console.table(phases.map(phase => ({
        phase: phase.phase,
        workingSetMb: phase.median.workingSetMb,
        privateBytesMb: phase.median.privateBytesMb ?? 'n/a',
        taskbarPrivateMb: phase.median.taskbarPrivateMb ?? 'n/a',
        totalWithTaskbarPrivateMb: phase.median.totalWithTaskbarPrivateMb ?? 'n/a',
        rendererJsHeapMb: phase.median.rendererJsHeapMb ?? 'n/a',
        canvasEstimateMb: phase.median.canvasBackingMbEstimate,
        processCount: phase.median.processCount,
        wallTiles: phase.samples.at(-1)!.renderer.wallTiles,
        images: phase.samples.at(-1)!.renderer.imageCount,
      })));
      console.log(`Memory benchmark report: ${reportPath}`);
    } finally {
      try {
        await closeElectronApp(electronApp);
      } finally {
        try {
          await rm(tempRoot, { recursive: true, force: true }).catch(() => undefined);
        } finally {
          await assertRepoTopLevelDirectoriesUnchanged(repoTopLevelDirectoriesBefore);
        }
      }
    }
  });
});

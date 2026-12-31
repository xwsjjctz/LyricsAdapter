/// <reference types="vitest/config" />
import path from 'path';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import electron, { type ElectronOptions } from 'vite-plugin-electron';
import tailwindcss from '@tailwindcss/vite';

// The renderer lives here while electron-builder reads the root package manifest.
const repoRoot = path.resolve(import.meta.dirname, '../..');
const startApp: ElectronOptions['onstart'] = ({ startup }) => {
  void startup(undefined, { cwd: repoRoot });
};

export default defineConfig(({ mode }) => {
    const isElectronDebug = mode === 'electron-debug';

    return {
      base: './',
      root: import.meta.dirname,
      envDir: repoRoot,
      publicDir: path.join(repoRoot, 'assets/player'),
      server: {
        fs: { allow: [repoRoot] },
        port: 3000,
        strictPort: true,
        // Renderer development is local-only. CDP/Inspector are also bound to
        // loopback in the dedicated debug workflow.
        host: '127.0.0.1',
        // Allow cross-origin requests from app://localhost (used in dev mode
        // by the app:// protocol proxy for origin-unified localStorage/IndexedDB).
        cors: {
          origin: ['app://localhost', 'http://127.0.0.1:3000'],
          credentials: true,
        },
        // HMR must use explicit host:port because the page origin is app://localhost
        // (no port). Without this, the HMR client would try ws://localhost:80 which
        // fails. By setting host+port explicitly, Vite injects __HMR_HOSTNAME__ and
        // __HMR_PORT__ into the client so it connects to ws://localhost:3000.
        hmr: {
          protocol: 'ws',
          host: '127.0.0.1',
          port: 3000,
        },
      },
      plugins: [
        react(),
        // Tailwind's internal lightningcss pass once stripped the standard
        // `backdrop-filter` declaration (keeping only the `-webkit-` form,
        // which Chromium 148 / Electron 42 ignores), silently killing every
        // packaged frosted-glass surface. Verified 2026-09 against the pinned
        // Tailwind version: both forms now survive `optimize: true`, so the
        // optimization is back on. If glass vanishes again in a packaged
        // build, diff `dist/assets/index-*.css` for `backdrop-filter:`.
        tailwindcss({ optimize: true }),
        electron([
          {
            entry: 'electron/main.ts',
            onstart: startApp,
            vite: {
              build: {
                // Bundled JS packages don't ship their node_modules directories.
                license: { fileName: 'licenses/main.md' },
                outDir: path.join(repoRoot, 'dist-electron'),
                sourcemap: isElectronDebug,
                rollupOptions: {
                  external: [
                    'electron',
                    'music-tag-native',
                    '@lyrics-adapter/macos-statusbar-native',
                  ]
                }
              }
            }
          },
          {
            entry: 'electron/preload.ts',
            onstart(args) {
              if ("electronApp" in process && process.electronApp) args.reload();
              else startApp(args);
            },
            vite: {
              build: {
                outDir: path.join(repoRoot, 'dist-electron'),
                sourcemap: isElectronDebug,
                lib: {
                  entry: 'electron/preload.ts',
                  formats: ['cjs'],
                  fileName: () => 'preload.cjs'
                },
                rollupOptions: {
                  external: ['electron']
                }
              }
            }
          },
          {
            // Utility process that runs one plugin in isolation (services/plugins/pluginProcess.ts).
            entry: 'electron/plugin-host/pluginHost.ts',
            onstart: startApp,
            vite: {
              build: {
                license: { fileName: 'licenses/plugin-host.md' },
                outDir: path.join(repoRoot, 'dist-electron'),
                sourcemap: isElectronDebug,
                rollupOptions: {
                  external: ['electron']
                }
              }
            }
          },
          {
            entry: 'electron/cleanup.ts',
            onstart: startApp,
            vite: {
              build: {
                outDir: path.join(repoRoot, 'dist-electron'),
                sourcemap: isElectronDebug,
                rollupOptions: {
                  external: ['electron']
                }
              }
            }
          }
        ])
      ],
      resolve: {
        alias: {
          '@': path.resolve(import.meta.dirname, 'src')
        }
      },
      build: {
        // Output must land at repo-root dist/ — windowManager.ts, appProtocol.ts
        // and electron-builder extraResources all reference <root>/dist.
        outDir: path.join(repoRoot, 'dist'),
        emptyOutDir: true,
        license: { fileName: 'licenses/renderer.md' },
        chunkSizeWarningLimit: 2000,
        // Use esbuild for CSS minification. Vite's default ('lightningcss'
        // when installed) strips the standard `backdrop-filter` and keeps only
        // the `-webkit-` form, which Chromium 148 / Electron 42 ignores.
        // esbuild preserves both declarations.
        cssMinify: 'esbuild',
        rollupOptions: {
          input: {
            index: path.resolve(import.meta.dirname, 'index.html'),
          },
          external: mode === 'production' ? ['electron'] : [],
          output: {
            // Rolldown (Vite 8) requires manualChunks as a function, not an object.
            manualChunks(id: string) {
              if (id.includes('node_modules/gsap')) return 'gsap';
              if (id.includes('node_modules/pinyin-pro')) return 'pinyin-pro';
            },
          },
        }
      },
      test: {
        root: repoRoot,
        globals: true,
        environment: 'jsdom',
        setupFiles: ['./legacy/electron/test/setup.ts'],
        include: ['legacy/electron/test/**/*.test.{ts,tsx}', 'scripts/tests/**/*.test.ts'],
        coverage: {
          provider: 'v8',
          include: [
            'legacy/electron/src/services/**/*.ts',
            'legacy/electron/src/hooks/**/*.ts',
            'legacy/electron/src/components/**/*.tsx',
            'legacy/electron/electron/utils/**/*.ts',
          ],
        },
      },
    };
});

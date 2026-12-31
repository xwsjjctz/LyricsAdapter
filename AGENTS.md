# LyricsAdapter

Electron + React + Vite music player. `@/` maps to `src/`.

## Working agreements

- Keep Electron in sync with SwiftUI and WinUI 3 when changing shared features,
  keyboard shortcuts or user-facing text.
- User instructions take precedence over local guidance within allowed permissions.
  Reuse existing authorization and preserve unrelated edits. Before changing behavior,
  identify the affected files, state readers and writers, and observable success criteria.
- Check assumptions against the code. Explain disagreements with evidence and
  correct mistakes. If blocked, try another in-scope approach and finish independent
  work. Ask only for material decisions about scope, data safety or permission.
  If a local rule blocks progress, link and quote it.
- During long tasks, briefly share findings or changes of direction about once a
  minute. Apply follow-up instructions to the work in progress unless the user redirects it.
- With `.codegraph/`, try CodeGraph first for code questions (`codegraph explore`,
  `codegraph node` or MCP). Use direct reads or `rg` for docs, exact text or an
  unavailable, stale or incomplete index. Do not create an index.
- Use relevant skills. See [OpenSpec](docs/agent-workflow.md) when requested or
  continuing an existing change. Ordinary edits need no proposal.

## Verification

Review the diff against the requested outcome. Trace affected callers and state
changes, or check links and commands for documentation. Report what you verified,
what you did not run and any remaining uncertainty.

**Run tests, typechecks or builds only in these cases.**

- The user requests them. For a general test request, run `npm test` for the
  local native app only.
- Before opening a GitHub PR into `master` or starting the release workflow,
  run `npm run check` on macOS or Windows. It builds and tests the local
  native app. PR Check covers both SwiftUI and WinUI 3.

Run Electron or plugin checks only on explicit request, even when updating
Electron code. A request for Electron tests alone excludes E2E. Run Electron
E2E only if the user specifically requests it.

When checks are authorized, cover IPC, preload, storage and native changes at the
affected integration or platform boundary. Inspect UI changes visually.

Use [.nvmrc](.nvmrc) and [package.json](package.json) for Node and npm scripts.
Start Vite or Electron when needed. [Debugging](docs/DEBUGGING.md) covers commands,
loopback ports and isolated E2E data. **Desktop development shares `~/.la` with the
installed app.** Stop only unneeded processes you started for this task.

## Ownership

- Keep `App.tsx` focused on wiring. Components read `useLibraryState(selector)`
  and emit intent via callbacks. Providers normalize data and resolve streams
  and downloads. Neither writes slots directly.
- Route new slot mutations through controllers using `useLibrarySlots` writers.
  `usePlayerController` owns cross-slot selection, online and playlist playback
  and lyrics. `useLibraryController` owns removal, reordering, metadata edits and
  completed downloads. Do not add new [direct writers](docs/architecture/overview.md#曲库状态的写入方).
- Browsing (`viewSlot`) must not interrupt playback (`activeSlotId`). Keep tracks,
  selection, time, filters and scroll per slot. `playlist` is play-only alongside
  `local`, `cloud` and `online`. [Startup](docs/architecture/playback-flow.md#启动恢复)
  restores the session paused. Live volume and mode are global and saved on the active slot.
- Preserve local/WebDAV path identity, lazy audio and cached `cover://` covers.
  Trace [storage](docs/architecture/persistence-current-state.md) through repositories
  and main-process stores before changing formats. Use `music-tag-native` and retain
  MP3 `node-id3` behavior unless migrating it explicitly.
- `electron/` owns windows, files, native integrations, protocols and proxies.
  Declare IPC once in `src/shared/ipcContract.ts`. Register via `electron/ipc/ipcMainTyped.ts`
  and expose via typed `invoke`/`listen`/`send` in `electron/preload.ts`. Renderer
  code uses `src/services/desktopAdapter.ts`. Only the bridge and its tests access
  `window.electron` directly.
- Use `src/services/logger.ts` or `electron/logger.ts` for diagnostics. Keep drag
  regions in `TitleBar.tsx`. Name icon controls with `aria-label` or native
  `accessibilityLabel`. Show essential help inline. No HTML `title` or native tooltips.

## Git

- Commit, push, open PRs or merge only as authorized. On `master`, create a focused
  branch before committing. Use [project conventions](CONTRIBUTING.md#git-工作流)
  unless the user or host specifies otherwise. Commit titles use a conventional
  prefix and a Chinese summary, normally within 72 characters. Push with upstream
  tracking and use a PR for `master`. Keep build outputs, `.playwright-mcp/` and
  `.codegraph/` untracked.
- Release only on explicit request. Review [localRelease.cjs](scripts/localRelease.cjs),
  bump `package.json` and the lockfile, commit and push the branch, then complete
  [verification](#verification). Follow the [dual-platform workflow](docs/DEBUGGING.md#构建与发布边界)
  before `npm run release:publish`. This automatically publishes both platforms after validation.
  Never push `v*` tags. GitHub creates the tag on publication.

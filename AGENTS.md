# LyricsAdapter

Active players are SwiftUI on macOS (`swiftui/`) and WinUI 3 on
Windows (`winui3/`). The Electron client is frozen.

## Working agreements

- Develop shared features, shortcuts and user-facing text in SwiftUI and
  WinUI 3 only. Keep those two apps aligned unless a platform-specific demo
  or change is requested. Do not port changes back to Electron.
- Preserve migration, recovery, packaging and shared plugin dependencies
  still used by the native apps. Freezing the client does not retire them.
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

- The user requests them. For a general test request, run `npm test`
  for the local native app.
- Before opening a GitHub PR into `master` or starting the release workflow,
  run `npm run check` on macOS or Windows. It builds and tests the local
  native app. PR Check covers both SwiftUI and WinUI 3.

Run Electron checks (including E2E) and plugin checks only when specifically requested.

When checks are authorized, cover changes at the affected integration or
platform boundary. Inspect UI changes visually.

Use [.nvmrc](.nvmrc) and [package.json](package.json) for Node and npm scripts.
Use `npm run swift:dev` on macOS or `npm run winui:dev` on Windows.
Development runs may share the installed app's data. Stop only unneeded
processes you started for this task.

## Ownership

- [SwiftUI](swiftui/README.md) owns macOS playback and persistence in
  `swiftui/Sources/LyricsAdapter/`. [WinUI 3](winui3/README.md) keeps its
  domain and stores in `winui3/Core/`, playback in `winui3/Playback/` and
  visuals in `winui3/Rendering/`. Trace both [state owners](docs/architecture/overview.md#曲库状态的写入方)
  before changing a shared feature.
- Keep browsing independent of playback and [restore sessions paused](docs/architecture/playback-flow.md#启动恢复).
  Preserve local and remote track identity, lazy audio loading and cached artwork.
  Trace the [storage formats](docs/architecture/persistence-current-state.md)
  through both native readers and writers before changing persisted data.
- Review [rendering](docs/architecture/rendering.md) when changing poster
  geometry or list transitions. Check hit testing, scrolling, resizing, the
  current track, repeated songs and reduced motion. Give icon controls
  accessible names. Show essential help inline and avoid tooltips.
- Keep the taskbar host in `winui3/windows-taskbar-host/`. WinUI builds the
  Win32 executable. The Electron installer also packages a build of this host.
- Use `packages/plugin-sdk/` for the public API and `packages/plugin-runtime/`
  for the Node host and shared contracts. Check macOS JavaScriptCore behavior
  separately. Keep active app code independent of `legacy/electron/`.
- The [archived client](legacy/electron/) is for compatibility work only.
  Its `@/` alias points to `legacy/electron/src/`. Keep its migration helper,
  recovery app and Windows transition installer working. Preserve root npm
  commands and the installed SSH agent's `scripts/buildMacRelease.sh` entry.

## Git

- Commit, push, open PRs or merge only as authorized. On `master`, create a focused
  branch before committing. Use [project conventions](CONTRIBUTING.md#git-工作流)
  unless the user or host specifies otherwise. Commit titles use a conventional
  prefix and a Chinese summary, normally within 72 characters. Push with upstream
  tracking and use a PR for `master`. Keep build outputs, `.playwright-mcp/` and
  `.codegraph/` untracked.
- Release only on explicit request. Review [localRelease.cjs](scripts/release/localRelease.cjs),
  bump `package.json` and the lockfile, commit and push the branch, then complete
  [verification](#verification). Follow the [dual-platform workflow](docs/release.md)
  before `npm run release:publish`. This automatically publishes both platforms after validation.
  Never push `v*` tags. GitHub creates the tag on publication.

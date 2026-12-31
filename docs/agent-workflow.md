# Working on LyricsAdapter

## Choose the scope

For ordinary work, identify the affected commands, state owners and observable outcome. Follow the [native architecture](architecture/overview.md) and [verification scope](DEBUGGING.md#验证范围). Use [AGENTS.md](../AGENTS.md) for authorization and repository conventions.

- For a platform experiment, change only the named app. Record the configuration, observed behavior and remaining gaps.
- For shared behavior, check SwiftUI and WinUI 3 together. Compare shortcuts, translated labels, persisted settings, playback and accessibility.
- Keep the frozen Electron client out of feature work. For compatibility changes trace the plugin contracts, migration helpers, recovery paths and [release inputs](release.md) that still depend on it.

## OpenSpec workflow

Use this workflow when the user requests OpenSpec or continues an existing change.
Claude and OpenCode commands and skills share these operations. Follow
[AGENTS.md](../AGENTS.md) for project boundaries and verification.

### Shared decisions

Use the named change or a clear match from context. If needed, inspect
`openspec list --json`. A sole active change still needs to match the request.
Ask only if the target or intended outcome remains ambiguous.

Use `openspec status --change "<name>" --json` for progress and
`openspec instructions <artifact-id> --change "<name>" --json` for dependencies,
templates and paths. If the CLI is unavailable, continue work that can be verified
from the repository and identify which operations remain blocked.

### Explore

Explain the relevant behavior, evidence, options and tradeoffs. Leave files
unchanged for an exploration-only request. If the user asks for implementation,
continue directly without an exit command or a new approval round.

### Propose

Reuse a matching change or create one with `openspec new change "<kebab-case-name>"`.
Preserve unrelated changes. Write artifacts in dependency order using the CLI's
templates and output paths. Refresh status as dependencies become ready.

A proposal is ready when the required `applyRequires` artifacts exist and reflect
the requested outcome and acceptance criteria. Continue to [Apply](#apply) if
implementation is also authorized.

### Apply

Read status and `openspec instructions apply --change "<name>" --json`, then the
returned `contextFiles`. Resume pending tasks. Repair missing artifacts from clear
requirements and keep them consistent with justified implementation changes.

Follow [verification](../AGENTS.md#verification). Mark tasks complete only when
their acceptance criteria are met. Leave unverified requirements open and explain
the gap. For `all_done`, confirm the recorded result. Archive only when authorized.

### Archive

Check status, unfinished tasks and delta specs against `openspec/specs/`. Ask
before archiving unfinished work unless the user already authorized that outcome.
Preserve incomplete checkboxes.

An archive request authorizes the local move. Sync pending deltas when the user
also authorized sync or finalization, preserving unrelated requirements. Otherwise
summarize the pending differences and ask whether to sync or archive as-is. No
decision is needed for identical specs. Resolve ambiguous deltas before applying them.

Move the entire change, including `.openspec.yaml`, to
`openspec/changes/archive/YYYY-MM-DD-<name>/` using today's date. If the destination
exists, check for a completed move. Never overwrite an archive. Use a supported
non-conflicting suffix or ask if none is available. Verify the destination and
report its path, sync status and any unfinished work.

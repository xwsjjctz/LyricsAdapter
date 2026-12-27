#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Install a separate copy outside the runner work tree. No checkout or
# repository tools are needed to reject an unrelated job before its first step.
set -eu
reject() {
    echo "This runner accepts only the owner's manual LyricsAdapter signing job." >&2
    exit 1
}
[[ "${GITHUB_REPOSITORY:-}" == xwsjjctz/LyricsAdapter ]] || reject
[[ "${GITHUB_EVENT_NAME:-}" == workflow_dispatch && "${GITHUB_JOB:-}" == mac ]] || reject
[[ "${GITHUB_ACTOR:-}" == xwsjjctz && "${GITHUB_TRIGGERING_ACTOR:-}" == xwsjjctz ]] || reject
[[ "${GITHUB_REF:-}" == refs/heads/dev || "${GITHUB_REF:-}" == refs/heads/master ]] || reject
[[ "${GITHUB_WORKFLOW_REF:-}" == "$GITHUB_REPOSITORY/.github/workflows/release.yml@$GITHUB_REF" ]] || reject
[[ "${GITHUB_SHA:-}" =~ ^[0-9a-f]{40}$ && "${GITHUB_WORKFLOW_SHA:-}" == "$GITHUB_SHA" ]] || reject
[[ "${RUNNER_ENVIRONMENT:-}" == self-hosted && "${RUNNER_OS:-}" == macOS && "${RUNNER_ARCH:-}" == ARM64 ]] || reject

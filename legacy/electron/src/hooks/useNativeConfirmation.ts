import { useLayoutEffect, useRef, useState } from 'react';
import { flushSync } from 'react-dom';
import { getDesktopAPI } from '@/services/desktopAdapter';
import type { ConfirmationState } from '@/types/confirmation';

/**
 * Returns the dialog to draw locally, or null while the system owns it.
 * Each open (including a retry after busy) gets one decision, independent of
 * playback renders and changing callback identities.
 */
export function useNativeConfirmation(
  dialog: ConfirmationState | null,
  onDecision: (confirmed: boolean) => void,
  getIcon?: () => Promise<string | undefined>,
): ConfirmationState | null {
  const confirm = dialog ? getDesktopAPI()?.ipc?.confirm : undefined;
  const [fallback, setFallback] = useState(false);
  const latest = useRef({ dialog, onDecision, getIcon });
  const open = dialog !== null;
  const busy = dialog?.busy;
  const error = dialog?.error;

  useLayoutEffect(() => { latest.current = { dialog, onDecision, getIcon }; });

  useLayoutEffect(() => {
    if (!open) { setFallback(false); return; }
    if (!confirm || fallback || busy) return;
    let active = true;
    // StrictMode can immediately dispose the first effect. Don't spawn a sheet
    // until the open has survived that cleanup.
    queueMicrotask(async () => {
      if (!active || !latest.current.dialog) return;
      const { title, message, cancelTitle, confirmTitle, destructive } = latest.current.dialog;
      const iconPng = await latest.current.getIcon?.().catch(() => undefined);
      if (!active) return;
      let result;
      try {
        result = await confirm({
          title, message: error ? `${message}\n\n${error}` : message,
          cancelTitle, confirmTitle, destructive,
          ...(iconPng ? { iconPng } : {}),
        });
      } catch {
        if (active) setFallback(true);
        return;
      }
      if (!active) return;
      if (!result?.ok || typeof result.data !== 'boolean') { setFallback(true); return; }
      // Don't approve a changed question (e.g. a selection pruned while open).
      const current = latest.current.dialog;
      const confirmed = result.data && current?.title === title && current.message === message;
      // Commit busy before an immediately rejected action can clear it again.
      // Otherwise two identical failures can be batched into no state change.
      flushSync(() => latest.current.onDecision(confirmed));
    });
    return () => { active = false; };
  }, [open, confirm, fallback, busy, error]);

  return confirm && !fallback ? null : dialog;
}

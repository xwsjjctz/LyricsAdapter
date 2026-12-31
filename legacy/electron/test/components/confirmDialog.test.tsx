import { StrictMode, useState } from 'react';
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import ConfirmDialog from '@/components/ConfirmDialog';

const bridge = vi.hoisted(() => ({ confirm: undefined as ReturnType<typeof vi.fn> | undefined }));
vi.mock('@/services/desktopAdapter', () => ({ getDesktopAPI: () => ({ ipc: bridge }) }));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));

function Harness({ onConfirm = vi.fn(), busy = false }: { onConfirm?: () => void; busy?: boolean }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" onClick={() => setOpen(true)}>Open</button>
      <ConfirmDialog isOpen={open} title="Remove?" message="Gone for good" confirmLabel="Remove"
        busy={busy} onConfirm={onConfirm} onCancel={() => setOpen(false)} />
    </>
  );
}

describe('ConfirmDialog', () => {
  beforeEach(() => {
    bridge.confirm = undefined;
    window.matchMedia = vi.fn().mockReturnValue({ matches: true }) as unknown as typeof window.matchMedia;
  });

  it('opens one native sheet in StrictMode and ignores a decision after close', async () => {
    let respond!: (result: unknown) => void;
    bridge.confirm = vi.fn(() => new Promise(resolve => { respond = resolve; }));
    const onConfirm = vi.fn();
    const view = (isOpen: boolean) => (
      <StrictMode>
        <ConfirmDialog isOpen={isOpen} title="Remove?" message="Keep files" confirmLabel="Remove"
          onConfirm={onConfirm} onCancel={vi.fn()} />
      </StrictMode>
    );
    const { rerender } = render(view(true));
    await waitFor(() => expect(bridge.confirm).toHaveBeenCalledTimes(1));
    rerender(view(true));
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(bridge.confirm).toHaveBeenCalledWith({
      title: 'Remove?', message: 'Keep files', confirmTitle: 'Remove', cancelTitle: 'common.cancel', destructive: true,
    });
    rerender(view(false));
    await act(async () => { respond({ ok: true, data: true }); });
    expect(onConfirm).not.toHaveBeenCalled();
    expect(bridge.confirm).toHaveBeenCalledTimes(1);
  });

  it('waits for the action and offers a native retry with the error; cancel never confirms', async () => {
    bridge.confirm = vi.fn().mockResolvedValueOnce({ ok: true, data: true }).mockResolvedValueOnce({ ok: true, data: false });
    const onConfirm = vi.fn();
    const onCancel = vi.fn();
    const props = { isOpen: true, title: 'Remove?', message: 'Keep files', confirmLabel: 'Remove', onConfirm, onCancel };
    const { rerender } = render(<ConfirmDialog {...props} />);
    await waitFor(() => expect(onConfirm).toHaveBeenCalledTimes(1));
    rerender(<ConfirmDialog {...props} busy />);
    expect(bridge.confirm).toHaveBeenCalledTimes(1);
    rerender(<ConfirmDialog {...props} error="Save failed" />);
    await waitFor(() => expect(onCancel).toHaveBeenCalledTimes(1));
    expect(bridge.confirm).toHaveBeenLastCalledWith(expect.objectContaining({ message: 'Keep files\n\nSave failed' }));
    expect(onConfirm).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('dialog')).toBeNull();
  });

  it('keeps the web confirmation usable if native IPC fails', async () => {
    bridge.confirm = vi.fn().mockRejectedValue(new Error('unavailable'));
    const onConfirm = vi.fn();
    render(<Harness onConfirm={onConfirm} />);
    fireEvent.click(screen.getByRole('button', { name: 'Open' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Remove' }));
    expect(onConfirm).toHaveBeenCalledTimes(1);
  });

  it('is a labelled modal dialog that takes focus', () => {
    render(<Harness />);
    fireEvent.click(screen.getByRole('button', { name: 'Open' }));
    const dialog = screen.getByRole('dialog', { name: 'Remove?' });
    expect(dialog).toHaveAttribute('aria-modal', 'true');
    expect(dialog).toContainElement(document.activeElement as HTMLElement);
  });

  it('keeps Tab inside the dialog', () => {
    render(<Harness />);
    fireEvent.click(screen.getByRole('button', { name: 'Open' }));
    const cancel = screen.getByRole('button', { name: 'common.cancel' });
    const confirm = screen.getByRole('button', { name: 'Remove' });
    confirm.focus();
    fireEvent.keyDown(confirm, { key: 'Tab' });
    expect(document.activeElement).toBe(cancel);
    fireEvent.keyDown(cancel, { key: 'Tab', shiftKey: true });
    expect(document.activeElement).toBe(confirm);
  });

  it('cancels on Escape without reaching window shortcuts and restores focus', async () => {
    const onWindowKey = vi.fn();
    window.addEventListener('keydown', onWindowKey);
    render(<Harness />);
    const opener = screen.getByRole('button', { name: 'Open' });
    opener.focus();
    fireEvent.click(opener);
    fireEvent.keyDown(screen.getByRole('button', { name: 'Remove' }), { key: 'Escape' });
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(onWindowKey).not.toHaveBeenCalled();
    expect(document.activeElement).toBe(opener);
    window.removeEventListener('keydown', onWindowKey);
  });

  it('blocks both actions while busy', () => {
    const onConfirm = vi.fn();
    render(<Harness busy onConfirm={onConfirm} />);
    fireEvent.click(screen.getByRole('button', { name: 'Open' }));
    fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' });
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Remove' })).toBeDisabled();
  });
});

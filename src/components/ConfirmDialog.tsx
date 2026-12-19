import React from 'react';
import { useTranslation } from 'react-i18next';
import { useNativeConfirmation } from '../hooks/useNativeConfirmation';
import GsapModal from './ui/GsapModal';
import Button from './ui/Button';

interface ConfirmDialogProps {
  isOpen: boolean;
  title: string;
  message: React.ReactNode;
  confirmLabel: string;
  /** Build only when the native sheet is about to open. */
  getIcon?: () => Promise<string | undefined>;
  /** `danger` for destructive actions, `primary` for everything else. */
  tone?: 'danger' | 'primary';
  /** Disables both actions while the confirmed work is in flight. */
  busy?: boolean;
  error?: string | null;
  onConfirm: () => void;
  onCancel: () => void;
}

/** System confirmation for text, with a themed fallback for rich content or missing IPC. */
const ConfirmDialog: React.FC<ConfirmDialogProps> = ({
  isOpen, title, message, confirmLabel, getIcon, tone = 'danger', busy = false, error, onConfirm, onCancel,
}) => {
  const { t } = useTranslation();
  const cancel = () => { if (!busy) onCancel(); };
  const cancelTitle = t('common.cancel');
  const local = useNativeConfirmation(isOpen && typeof message === 'string' ? {
    title, message, confirmTitle: confirmLabel, cancelTitle, destructive: tone === 'danger',
    busy, error: error ?? '',
  } : null, confirmed => confirmed ? onConfirm() : cancel(), getIcon);
  return (
    <GsapModal
      isOpen={isOpen && (typeof message !== 'string' || !!local)}
      onDismiss={cancel}
      overlayClassName="z-50"
      overlayStyle={{ backgroundColor: 'rgba(0,0,0,0.5)' }}
      panelClassName="confirm-dialog r-surface p-6 max-w-md w-full mx-4 shadow-2xl"
    >
      <h3 className="text-lg font-semibold mb-2" style={{ color: 'var(--theme-text-primary)' }}>{title}</h3>
      <p className="mb-4" style={{ color: 'var(--theme-text-secondary)' }}>{message}</p>
      {error && <p role="alert" className="mb-4" style={{ color: 'var(--theme-error)' }}>{error}</p>}
      <div className="confirm-dialog__actions flex justify-end gap-3">
        <Button variant="ghost" onClick={cancel} disabled={busy}>{cancelTitle}</Button>
        <Button variant={tone} onClick={onConfirm} disabled={busy}>{confirmLabel}</Button>
      </div>
    </GsapModal>
  );
};

export default ConfirmDialog;

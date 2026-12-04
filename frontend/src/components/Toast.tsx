import { AlertIcon, CheckIcon, CrossIcon, InfoIcon } from '../icons';

export interface ToastState {
  kind: 'success' | 'warning' | 'error' | 'info';
  message: string;
}

interface ToastProps {
  toast: ToastState | null;
  onClose: () => void;
}

export function Toast({ toast, onClose }: ToastProps) {
  if (!toast) {
    return null;
  }
  return (
    <div className={`toast toast-${toast.kind}`} role="status" aria-live="polite">
      <span className="toast-icon">
        {toast.kind === 'success' ? (
          <CheckIcon width={16} height={16} />
        ) : toast.kind === 'error' || toast.kind === 'warning' ? (
          <AlertIcon width={16} height={16} />
        ) : (
          <InfoIcon width={16} height={16} />
        )}
      </span>
      <span className="toast-message">{toast.message}</span>
      <button className="toast-close" type="button" onClick={onClose} aria-label="关闭提示">
        <CrossIcon width={13} height={13} />
      </button>
    </div>
  );
}

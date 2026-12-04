import { useEffect, useRef } from 'react';

export interface ConfirmState {
  title: string;
  description: string;
  confirmLabel: string;
  tone?: 'primary' | 'danger';
  onConfirm: () => void;
}

interface ConfirmDialogProps {
  state: ConfirmState | null;
  onCancel: () => void;
}

export function ConfirmDialog({ state, onCancel }: ConfirmDialogProps) {
  const confirmRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    if (!state) {
      return;
    }
    confirmRef.current?.focus();
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        onCancel();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [state, onCancel]);

  if (!state) {
    return null;
  }

  return (
    <div className="modal-overlay" role="presentation" onMouseDown={onCancel}>
      <div
        className="modal-card"
        role="dialog"
        aria-modal="true"
        aria-labelledby="confirm-title"
        onMouseDown={(event) => event.stopPropagation()}
      >
        <h3 id="confirm-title">{state.title}</h3>
        <p>{state.description}</p>
        <div className="modal-actions">
          <button className="btn btn-ghost" type="button" onClick={onCancel}>
            取消
          </button>
          <button
            ref={confirmRef}
            className={`btn ${state.tone === 'danger' ? 'btn-danger' : 'btn-primary'}`}
            type="button"
            onClick={() => {
              onCancel();
              state.onConfirm();
            }}
          >
            {state.confirmLabel}
          </button>
        </div>
      </div>
    </div>
  );
}

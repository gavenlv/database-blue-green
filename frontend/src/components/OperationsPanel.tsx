import type { OperationRecord } from '../api';
import {
  engineLabel,
  formatDuration,
  formatTime,
  operationLabel,
  statusLabel,
} from '../format';
import { SpinnerIcon } from '../icons';

interface OperationsPanelProps {
  operations: OperationRecord[];
  currentOperation: OperationRecord | null;
  busy: string | null;
}

export function OperationsPanel({ operations, currentOperation, busy }: OperationsPanelProps) {
  const running = currentOperation ?? null;

  return (
    <section className="panel operations-panel">
      <header className="panel-head">
        <div>
          <h2>操作记录</h2>
          <p>切换、回填与校验的最近 20 次执行结果</p>
        </div>
        {running ? (
          <span className="running-pill">
            <SpinnerIcon width={14} height={14} />
            {operationLabel(running.type)}执行中
          </span>
        ) : null}
      </header>

      {running || busy ? (
        <div className="running-banner">
          <SpinnerIcon width={16} height={16} />
          <div>
            <strong>{operationLabel(running?.type ?? busy ?? '操作')}</strong>
            <span>
              范围 {engineLabel(running?.engineScope ?? 'ALL')} · 开始于 {formatTime(running?.startedAt)}
            </span>
          </div>
        </div>
      ) : null}

      <div className="table-wrap">
        <table className="ops-table">
          <thead>
            <tr>
              <th>开始时间</th>
              <th>操作</th>
              <th>范围</th>
              <th>状态</th>
              <th>说明</th>
              <th className="num">耗时</th>
            </tr>
          </thead>
          <tbody>
            {operations.length === 0 ? (
              <tr>
                <td colSpan={6} className="empty-cell">
                  暂无操作记录
                </td>
              </tr>
            ) : (
              operations.map((operation) => (
                <tr key={operation.id}>
                  <td className="mono" title={operation.startedAt}>
                    {formatTime(operation.startedAt)}
                  </td>
                  <td>{operationLabel(operation.type)}</td>
                  <td>{engineLabel(operation.engineScope)}</td>
                  <td>
                    <span className={`op-status op-${operation.status.toLowerCase()}`}>
                      {statusLabel(operation.status)}
                    </span>
                  </td>
                  <td className="message-cell" title={operation.message}>
                    {operation.message}
                  </td>
                  <td className="num mono">{formatDuration(operation.durationMs)}</td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>
    </section>
  );
}

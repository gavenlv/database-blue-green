import type { EngineStatus, Target } from '../api';
import {
  checkLabel,
  formatAmount,
  formatDuration,
  formatNumber,
  formatPercent,
  formatSigned,
  timeAgo,
} from '../format';
import { AlertIcon, CheckIcon, CrossIcon, DatabaseIcon } from '../icons';
import { Sparkline } from './Sparkline';

interface TrendSample {
  t: number;
  blue: number;
  green: number;
}

interface EngineCardProps {
  status: EngineStatus;
  samples: TrendSample[];
  busy: string | null;
  onVerify: () => void;
  onBackfill: () => void;
  onSwitch: (target: Target) => void;
}

function Metric({
  label,
  value,
  tone = 'neutral',
  suffix,
}: {
  label: string;
  value: string;
  tone?: 'blue' | 'green' | 'neutral' | 'ok' | 'warn' | 'danger';
  suffix?: string;
}) {
  return (
    <div className={`metric metric-${tone}`}>
      <span className="metric-label">{label}</span>
      <span className="metric-value">
        {value}
        {suffix ? <small>{suffix}</small> : null}
      </span>
    </div>
  );
}

export function EngineCard({
  status,
  samples,
  busy,
  onVerify,
  onBackfill,
  onSwitch,
}: EngineCardProps) {
  const reachable = status.reachable;
  const target = status.activeTarget;
  const nextTarget: Target = target === 'GREEN' ? 'BLUE' : 'GREEN';
  const semantic = status.engine === 'SS';
  const blueObjects = status.blueObjects ?? { datasets: 0, charts: 0, dashboards: 0 };
  const greenObjects = status.greenObjects ?? { datasets: 0, charts: 0, dashboards: 0 };
  const amountDiffText =
    status.amountDiff === 0
      ? '0.00'
      : `${status.amountDiff > 0 ? '+' : '-'}${formatAmount(Math.abs(status.amountDiff))}`;
  const actionDisabled = !reachable || busy !== null;

  return (
    <section className={`engine-card engine-${status.engine.toLowerCase()}`}>
      <header className="engine-head">
        <div className="engine-identity">
          <span className="engine-mark">
            <DatabaseIcon width={18} height={18} />
            <b>{status.engine}</b>
          </span>
          <div>
            <h2>{status.displayName}</h2>
            <p>
              {status.engine === 'PG'
                ? 'api.orders · 视图读写入口'
                : status.engine === 'CH'
                  ? 'bluegreen.api_orders · FINAL 读入口'
                  : 'dashboard / chart / dataset · 语义层读入口'}
            </p>
          </div>
        </div>
        <div className="engine-badges">
          <span className={`reachability ${reachable ? 'is-up' : 'is-down'}`}>
            <i />
            {reachable ? '可达' : '不可达'}
          </span>
          <span className={`badge ${target === 'GREEN' ? 'badge-green' : 'badge-blue'}`}>
            {target ?? '—'}
          </span>
          <span className={`badge ${status.inSync ? 'badge-ok' : 'badge-warn'}`}>
            {status.inSync ? '已同步' : '未同步'}
          </span>
        </div>
      </header>

      {status.error ? (
        <div className="alert alert-error">
          <AlertIcon width={16} height={16} />
          <span>{status.error}</span>
        </div>
      ) : null}

      <div className="metric-grid">
        {semantic ? (
          <>
            <Metric label="BLUE 对象数" value={formatNumber(status.blue.rows)} tone="blue" />
            <Metric label="GREEN 对象数" value={formatNumber(status.green.rows)} tone="green" />
            <Metric
              label="对象差（蓝 - 绿）"
              value={formatSigned(status.rowDiff)}
              tone={status.rowDiff === 0 ? 'ok' : 'danger'}
            />
            <Metric
              label="数据集（蓝 → 绿）"
              value={`${formatNumber(blueObjects.datasets)} → ${formatNumber(greenObjects.datasets)}`}
            />
            <Metric
              label="图表（蓝 → 绿）"
              value={`${formatNumber(blueObjects.charts)} → ${formatNumber(greenObjects.charts)}`}
            />
            <Metric
              label="看板（蓝 → 绿）"
              value={`${formatNumber(blueObjects.dashboards)} → ${formatNumber(greenObjects.dashboards)}`}
            />
          </>
        ) : (
          <>
            <Metric label="BLUE 行数" value={formatNumber(status.blue.rows)} tone="blue" />
            <Metric label="GREEN 行数" value={formatNumber(status.green.rows)} tone="green" />
            <Metric
              label="行数差（蓝 - 绿）"
              value={formatSigned(status.rowDiff)}
              tone={status.rowDiff === 0 ? 'ok' : 'danger'}
            />
            <Metric
              label="BLUE 金额合计"
              value={formatAmount(status.blue.amountSum)}
              tone="blue"
              suffix="CNY"
            />
            <Metric
              label="GREEN 金额合计"
              value={formatAmount(status.green.amountSum)}
              tone="green"
              suffix="CNY"
            />
            <Metric
              label="金额差（蓝 - 绿）"
              value={amountDiffText}
              tone={status.amountDiff === 0 ? 'ok' : 'danger'}
              suffix="CNY"
            />
          </>
        )}
      </div>

      <div className="progress-block">
        <div className="block-head">
          <span>{semantic ? '影子对象复制' : '历史回填'}</span>
          <span className={status.backfill.completed ? 'text-ok' : 'text-warn'}>
            {formatPercent(status.backfill.percent)}
            {status.backfill.completed ? ' · 已完成' : ' · 进行中'}
          </span>
        </div>
        <div className="progress-track">
          <div
            className={`progress-fill ${status.backfill.completed ? 'is-complete' : ''}`}
            style={{ width: `${Math.max(0, Math.min(100, status.backfill.percent))}%` }}
          />
        </div>
        <div className="progress-meta">
          {semantic ? (
            <>
              <span>已复制 {formatNumber(status.backfill.lastId)}</span>
              <span>共 {formatNumber(status.backfill.maxId)} 个待复制对象</span>
            </>
          ) : (
            <>
              <span>last_id {formatNumber(status.backfill.lastId)}</span>
              <span>
                绿表 {formatNumber(status.green.rows)} / 蓝表 {formatNumber(status.blue.rows)} 行
              </span>
            </>
          )}
        </div>
      </div>

      <div className="verify-block">
        <div className="block-head">
          <span>一致性校验</span>
          <span className="muted">
            {status.lastVerification
              ? `${timeAgo(status.lastVerification.verifiedAt)} · ${formatDuration(
                  status.lastVerification.durationMs,
                )}`
              : '尚未执行'}
          </span>
        </div>
        {status.lastVerification ? (
          <div className="check-list">
            {status.lastVerification.checks.map((check) => (
              <span
                key={check.name}
                className={`check-chip ${check.passed ? 'is-pass' : 'is-fail'}`}
                title={check.detail}
              >
                {check.passed ? <CheckIcon width={13} height={13} /> : <CrossIcon width={13} height={13} />}
                {checkLabel(check.name)}
                <em>{check.detail}</em>
              </span>
            ))}
          </div>
        ) : (
          <p className="muted small">
            {semantic
              ? '点击下方“校验”生成五项语义层一致性结果。'
              : '点击下方“校验”生成三项一致性结果。'}
          </p>
        )}
      </div>

      {status.issues.length > 0 ? (
        <ul className="issue-list">
          {status.issues.map((issue) => (
            <li key={issue}>
              <AlertIcon width={13} height={13} />
              {issue}
            </li>
          ))}
        </ul>
      ) : null}

      <div className="trend-block">
        <div className="block-head">
          <span>行数趋势</span>
          <span className="legend">
            <i className="legend-blue" /> BLUE
            <i className="legend-green" /> GREEN
          </span>
        </div>
        <Sparkline samples={samples} />
      </div>

      <footer className="engine-actions">
        <button className="btn btn-ghost" type="button" disabled={actionDisabled} onClick={onVerify}>
          校验
        </button>
        <button className="btn btn-ghost" type="button" disabled={actionDisabled} onClick={onBackfill}>
          {semantic ? '同步' : '回填'}
        </button>
        <button
          className={`btn ${nextTarget === 'GREEN' ? 'btn-primary' : 'btn-warn'}`}
          type="button"
          disabled={actionDisabled}
          onClick={() => onSwitch(nextTarget)}
        >
          {nextTarget === 'GREEN' ? '切换至 GREEN' : '回滚至 BLUE'}
        </button>
      </footer>
    </section>
  );
}

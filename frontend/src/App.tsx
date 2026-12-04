import { useCallback, useEffect, useState, type ReactNode } from 'react';
import {
  api,
  ApiError,
  type EngineName,
  type EngineScope,
  type EngineStatus,
  type OperationRecord,
  type ServiceInfo,
  type SyncStatus,
  type Target,
  type VerifyResult,
} from './api';
import { EngineCard } from './components/EngineCard';
import { OperationsPanel } from './components/OperationsPanel';
import { ConfirmDialog, type ConfirmState } from './components/ConfirmDialog';
import { Toast, type ToastState } from './components/Toast';
import {
  formatDateTime,
  formatDuration,
  formatTime,
  timeAgo,
} from './format';
import {
  AlertIcon,
  CheckIcon,
  ClockIcon,
  DatabaseIcon,
  MoonIcon,
  PlayIcon,
  RefreshIcon,
  ShieldIcon,
  SunIcon,
} from './icons';

type Theme = 'dark' | 'light';

interface TrendSample {
  t: number;
  blue: number;
  green: number;
}

type TrendMap = Record<EngineName, TrendSample[]>;

const EMPTY_TRENDS: TrendMap = { PG: [], CH: [], SS: [] };

function errorMessage(error: unknown): string {
  if (error instanceof ApiError) {
    if (error.problem?.fields) {
      return Object.entries(error.problem.fields)
        .map(([field, message]) => `${field}: ${message}`)
        .join('；');
    }
    return error.message;
  }
  if (error instanceof Error) {
    return error.message;
  }
  return String(error);
}

function Kpi({
  label,
  value,
  sub,
  tone,
  icon,
}: {
  label: string;
  value: string;
  sub: string;
  tone: 'ok' | 'warn' | 'danger' | 'neutral';
  icon: ReactNode;
}) {
  return (
    <div className={`kpi kpi-${tone}`}>
      <span className="kpi-icon">{icon}</span>
      <div className="kpi-body">
        <span className="kpi-label">{label}</span>
        <strong>{value}</strong>
        <span className="kpi-sub">{sub}</span>
      </div>
    </div>
  );
}

export default function App() {
  const [status, setStatus] = useState<SyncStatus | null>(null);
  const [info, setInfo] = useState<ServiceInfo | null>(null);
  const [trends, setTrends] = useState<TrendMap>(EMPTY_TRENDS);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [autoRefresh, setAutoRefresh] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [toast, setToast] = useState<ToastState | null>(null);
  const [confirm, setConfirm] = useState<ConfirmState | null>(null);
  const [theme, setTheme] = useState<Theme>(() => {
    const saved = localStorage.getItem('bg-theme');
    return saved === 'light' ? 'light' : 'dark';
  });

  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem('bg-theme', theme);
  }, [theme]);

  const refresh = useCallback(async () => {
    try {
      const next = await api.status();
      setStatus(next);
      setError(null);
      setTrends((previous) => {
        const updated: TrendMap = { PG: [...previous.PG], CH: [...previous.CH], SS: [...previous.SS] };
        for (const engine of next.engines) {
          if (!engine.reachable) {
            continue;
          }
          updated[engine.engine] = [
            ...updated[engine.engine],
            { t: Date.now(), blue: engine.blue.rows, green: engine.green.rows },
          ].slice(-40);
        }
        return updated;
      });
    } catch (requestError) {
      setError(errorMessage(requestError));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void refresh();
    api
      .info()
      .then(setInfo)
      .catch(() => undefined);
  }, [refresh]);

  useEffect(() => {
    if (!autoRefresh) {
      return;
    }
    const id = window.setInterval(() => {
      if (document.visibilityState === 'visible') {
        void refresh();
      }
    }, 5000);
    return () => window.clearInterval(id);
  }, [autoRefresh, refresh]);

  useEffect(() => {
    if (!toast) {
      return;
    }
    const id = window.setTimeout(() => setToast(null), 6000);
    return () => window.clearTimeout(id);
  }, [toast]);

  const perform = useCallback(
    async (label: string, action: () => Promise<OperationRecord>) => {
      setBusy(label);
      try {
        const record = await action();
        const kind =
          record.status === 'SUCCEEDED' ? 'success' : record.status === 'PARTIAL' ? 'warning' : 'error';
        setToast({ kind, message: `${label}：${record.message}` });
        await refresh();
      } catch (requestError) {
        setToast({ kind: 'error', message: `${label}失败：${errorMessage(requestError)}` });
      } finally {
        setBusy(null);
      }
    },
    [refresh],
  );

  const verifyAll = () => perform('全部一致性校验', () => api.verify('ALL'));
  const backfillAll = () => perform('全部历史回填', () => api.backfill({ engine: 'ALL' }));

  const askPipeline = () => {
    setConfirm({
      title: '执行完整发布流水线？',
      description:
        '将依次执行：初始校验 → 历史回填 → 门禁校验 → 切换至 GREEN → 切换后复验。任一步失败都会中止，切换前校验不通过会拒绝切换。',
      confirmLabel: '执行流水线',
      tone: 'primary',
      onConfirm: () => perform('发布流水线', () => api.pipeline({ engine: 'ALL' })),
    });
  };

  const askSwitch = (engine: EngineStatus, target: Target) => {
    const rollback = target === 'BLUE';
    setConfirm({
      title: rollback
        ? `回滚 ${engine.displayName} 到 BLUE？`
        : `切换 ${engine.displayName} 到 GREEN？`,
      description: rollback
        ? '读入口将切回蓝表。双向双写仍保留，切换期间的增量不会丢失，可随时再次切绿。'
        : '切换前会检查回填完成状态并执行一致性校验，不通过将拒绝切换。切换是原子视图重指向。',
      confirmLabel: rollback ? '确认回滚' : '确认切换',
      tone: rollback ? 'danger' : 'primary',
      onConfirm: () =>
        perform(
          `${engine.displayName} ${rollback ? '回滚' : '切换'}`,
          () =>
            rollback
              ? api.rollback(engine.engine)
              : api.switchTarget(engine.engine, 'GREEN'),
        ),
    });
  };

  const engines = status?.engines ?? [];
  const reachable = engines.filter((engine) => engine.reachable).length;
  const issueCount = engines.reduce((total, engine) => total + engine.issues.length, 0);
  const latestVerification: VerifyResult | null =
    engines
      .map((engine) => engine.lastVerification)
      .filter((verification): verification is VerifyResult => verification !== null)
      .sort((left, right) => new Date(right.verifiedAt).getTime() - new Date(left.verifiedAt).getTime())[0] ??
    null;
  const targetSummary = engines.length
    ? engines.map((engine) => `${engine.engine} ${engine.activeTarget ?? '—'}`).join(' · ')
    : '—';
  const latestSwitch = engines
    .map((engine) => engine.switchedAt)
    .filter((value): value is string => Boolean(value))
    .sort((left, right) => new Date(right).getTime() - new Date(left).getTime())[0];
  const busyOrRunning = busy !== null || Boolean(status?.operationInProgress);
  const overallTone = !status ? 'neutral' : status.healthy ? 'ok' : 'danger';

  return (
    <div className="app-shell">
      <div className="backdrop" aria-hidden="true" />
      <div className="page">
        <header className="topbar">
          <div className="brand">
            <div className="brand-mark" aria-hidden="true">
              <span />
              <span />
            </div>
            <div>
              <h1>Blue/Green 数据同步控制台</h1>
              <p>PostgreSQL · ClickHouse · Superset 语义层蓝绿发布监控</p>
            </div>
          </div>
          <div className="topbar-right">
            <div className="env-badges">
              <span className="badge badge-env">{status?.environment ?? info?.environment ?? 'local'}</span>
              <span className="badge badge-version">v{status?.version ?? info?.version ?? '—'}</span>
              <span className={`badge ${status?.healthy ? 'badge-ok' : 'badge-warn'}`}>
                {status ? (status.healthy ? '健康' : '降级') : '加载中'}
              </span>
            </div>
            <label className="switch-control">
              <input
                type="checkbox"
                checked={autoRefresh}
                onChange={(event) => setAutoRefresh(event.target.checked)}
              />
              <span className="switch-track" aria-hidden="true">
                <span />
              </span>
              自动刷新 5s
            </label>
            <button
              className="icon-button"
              type="button"
              onClick={() => void refresh()}
              aria-label="立即刷新"
              title="立即刷新"
            >
              <RefreshIcon className={loading ? 'spin' : ''} />
            </button>
            <button
              className="icon-button"
              type="button"
              onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')}
              aria-label="切换主题"
              title={theme === 'dark' ? '切换为浅色' : '切换为深色'}
            >
              {theme === 'dark' ? <SunIcon /> : <MoonIcon />}
            </button>
          </div>
        </header>

        <div className="toolbar">
          <div className="toolbar-meta">
            <span>
              <ClockIcon width={14} height={14} /> 服务端时间 {status ? formatTime(status.timestamp) : '—'}
            </span>
            <span className="separator" />
            <span>{engines.length ? `${reachable}/${engines.length} 引擎可达` : '等待数据'}</span>
            {latestSwitch ? (
              <>
                <span className="separator" />
                <span>最近切换 {formatDateTime(latestSwitch)}</span>
              </>
            ) : null}
          </div>
          <div className="toolbar-actions">
            <button className="btn btn-ghost" type="button" onClick={verifyAll} disabled={busyOrRunning}>
              <ShieldIcon width={14} height={14} />
              全部校验
            </button>
            <button className="btn btn-ghost" type="button" onClick={backfillAll} disabled={busyOrRunning}>
              <DatabaseIcon width={14} height={14} />
              全部回填
            </button>
            <button className="btn btn-primary" type="button" onClick={askPipeline} disabled={busyOrRunning}>
              <PlayIcon width={14} height={14} />
              发布流水线
            </button>
          </div>
        </div>

        {error ? (
          <div className="alert alert-error page-alert">
            <AlertIcon width={16} height={16} />
            <div>
              <strong>无法获取最新状态</strong>
              <span>{error}</span>
            </div>
            <button className="btn btn-ghost" type="button" onClick={() => void refresh()}>
              重试
            </button>
          </div>
        ) : null}

        {loading && !status ? (
          <div className="kpi-grid">
            {Array.from({ length: 4 }).map((_, index) => (
              <div className="kpi skeleton" key={index} />
            ))}
          </div>
        ) : (
          <div className="kpi-grid">
            <Kpi
              label="总体健康"
              value={status ? (status.healthy ? '正常' : '降级') : '—'}
              sub={`${reachable}/${engines.length} 引擎可达`}
              tone={overallTone}
              icon={status?.healthy ? <CheckIcon /> : <AlertIcon />}
            />
            <Kpi
              label="数据同步"
              value={status ? (status.synchronizedState ? '已同步' : '未同步') : '—'}
              sub={issueCount === 0 ? '行数与金额一致' : `${issueCount} 项待处理`}
              tone={!status ? 'neutral' : status.synchronizedState ? 'ok' : 'warn'}
              icon={status?.synchronizedState ? <ShieldIcon /> : <AlertIcon />}
            />
            <Kpi
              label="当前读入口"
              value={targetSummary}
              sub={latestSwitch ? `最近切换 ${timeAgo(latestSwitch)}` : '尚未切换'}
              tone="neutral"
              icon={<DatabaseIcon />}
            />
            <Kpi
              label="最近一致性校验"
              value={
                latestVerification ? (latestVerification.passed ? '通过' : '未通过') : '未校验'
              }
              sub={
                latestVerification
                  ? `${timeAgo(latestVerification.verifiedAt)} · ${formatDuration(
                      latestVerification.durationMs,
                    )}`
                  : '等待首次校验'
              }
              tone={
                !latestVerification ? 'neutral' : latestVerification.passed ? 'ok' : 'danger'
              }
              icon={latestVerification?.passed ? <CheckIcon /> : <ShieldIcon />}
            />
          </div>
        )}

        {engines.length === 0 && !loading ? (
          <div className="empty-state">
            <AlertIcon width={22} height={22} />
            <h2>没有可用的引擎状态</h2>
            <p>请确认 PostgreSQL、ClickHouse 与 Superset 已启动，并已执行数据库迁移。</p>
          </div>
        ) : (
          <div className="engine-grid">
            {engines.map((engine) => (
              <EngineCard
                key={engine.engine}
                status={engine}
                samples={trends[engine.engine]}
                busy={busy ?? (status?.operationInProgress ? '操作中' : null)}
                onVerify={() =>
                  perform(`${engine.displayName} 校验`, () => api.verify(engine.engine as EngineScope))
                }
                onBackfill={() =>
                  perform(`${engine.displayName} 回填`, () =>
                    api.backfill({ engine: engine.engine as EngineScope }),
                  )
                }
                onSwitch={(target) => askSwitch(engine, target)}
              />
            ))}
          </div>
        )}

        <OperationsPanel
          operations={status?.recentOperations ?? []}
          currentOperation={status?.currentOperation ?? null}
          busy={busy}
        />

        <footer className="page-footer">
          <span>
            API <code>/api/status</code> · 自动刷新 {autoRefresh ? '每 5 秒' : '已关闭'}
          </span>
          <span>
            {info
              ? `Java ${info.javaVersion} · ${info.name} ${info.version}`
              : 'Java 25 · Spring Boot'}
          </span>
        </footer>
      </div>

      <ConfirmDialog state={confirm} onCancel={() => setConfirm(null)} />
      <Toast toast={toast} onClose={() => setToast(null)} />
    </div>
  );
}

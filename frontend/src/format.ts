import type { EngineName, EngineScope, OperationStatus, Target } from './api';

const numberFormatter = new Intl.NumberFormat('zh-CN');
const amountFormatter = new Intl.NumberFormat('zh-CN', {
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});
const dateTimeFormatter = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hour12: false,
});
const timeFormatter = new Intl.DateTimeFormat('zh-CN', {
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hour12: false,
});

export function formatNumber(value: number | null | undefined): string {
  if (value === null || value === undefined || Number.isNaN(value)) {
    return '—';
  }
  return numberFormatter.format(value);
}

export function formatSigned(value: number | null | undefined): string {
  if (value === null || value === undefined || Number.isNaN(value)) {
    return '—';
  }
  if (value === 0) {
    return '0';
  }
  return `${value > 0 ? '+' : ''}${numberFormatter.format(value)}`;
}

export function formatAmount(value: number | string | null | undefined): string {
  if (value === null || value === undefined || value === '') {
    return '—';
  }
  const numeric = typeof value === 'number' ? value : Number(value);
  if (Number.isNaN(numeric)) {
    return '—';
  }
  return amountFormatter.format(numeric);
}

export function formatPercent(value: number | null | undefined): string {
  if (value === null || value === undefined || Number.isNaN(value)) {
    return '—';
  }
  return `${value.toFixed(value >= 100 ? 0 : 1)}%`;
}

export function formatDateTime(value: string | null | undefined): string {
  if (!value) {
    return '—';
  }
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) {
    return '—';
  }
  return dateTimeFormatter.format(date);
}

export function formatTime(value: string | null | undefined): string {
  if (!value) {
    return '—';
  }
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) {
    return '—';
  }
  return timeFormatter.format(date);
}

export function timeAgo(value: string | null | undefined): string {
  if (!value) {
    return '—';
  }
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) {
    return '—';
  }
  const seconds = Math.max(0, Math.floor((Date.now() - date.getTime()) / 1000));
  if (seconds < 10) {
    return '刚刚';
  }
  if (seconds < 60) {
    return `${seconds} 秒前`;
  }
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) {
    return `${minutes} 分钟前`;
  }
  const hours = Math.floor(minutes / 60);
  if (hours < 24) {
    return `${hours} 小时前`;
  }
  return `${Math.floor(hours / 24)} 天前`;
}

export function formatDuration(ms: number | null | undefined): string {
  if (ms === null || ms === undefined || Number.isNaN(ms)) {
    return '—';
  }
  if (ms < 1000) {
    return `${ms} ms`;
  }
  return `${(ms / 1000).toFixed(2)} s`;
}

export function engineLabel(engine: EngineName | EngineScope): string {
  switch (engine) {
    case 'PG':
      return 'PostgreSQL';
    case 'CH':
      return 'ClickHouse';
    case 'SS':
      return 'Superset';
    default:
      return '全部引擎';
  }
}

export function targetLabel(target: Target | null): string {
  if (target === 'GREEN') {
    return 'GREEN';
  }
  if (target === 'BLUE') {
    return 'BLUE';
  }
  return '—';
}

export function operationLabel(type: string): string {
  const labels: Record<string, string> = {
    BACKFILL: '历史回填',
    VERIFY: '一致性校验',
    SWITCH: '切换读入口',
    ROLLBACK: '回滚',
    PIPELINE: '发布流水线',
    SCHEDULED_VERIFY: '定时校验',
  };
  return labels[type] ?? type;
}

export function statusLabel(status: OperationStatus): string {
  const labels: Record<OperationStatus, string> = {
    RUNNING: '执行中',
    SUCCEEDED: '成功',
    FAILED: '失败',
    PARTIAL: '部分成功',
  };
  return labels[status] ?? status;
}

export function checkLabel(name: string): string {
  const labels: Record<string, string> = {
    row_count: '行数一致',
    amount_sum: '金额合计一致',
    content_diff: '逐行内容一致',
    physical_rows: '镜像行数一致',
    dataset_mirror: '数据集结构完整',
    chart_mirror: '图表定义已镜像',
    dashboard_bindings: '看板引用完整',
    orphan_objects: '映射无孤儿',
  };
  return labels[name] ?? name;
}

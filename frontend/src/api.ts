export type EngineName = 'PG' | 'CH' | 'SS';
export type EngineScope = 'ALL' | 'PG' | 'CH' | 'SS';
export type Target = 'BLUE' | 'GREEN';
export type OperationStatus = 'RUNNING' | 'SUCCEEDED' | 'FAILED' | 'PARTIAL';

export interface TableMetrics {
  rows: number;
  amountSum: number;
  maxId: number;
}

export interface ObjectMetrics {
  datasets: number;
  charts: number;
  dashboards: number;
}

export interface BackfillProgress {
  lastId: number;
  maxId: number;
  percent: number;
  completed: boolean;
  updatedAt: string | null;
}

export interface VerifyCheck {
  name: string;
  passed: boolean;
  detail: string;
}

export interface VerifyResult {
  passed: boolean;
  verifiedAt: string;
  durationMs: number;
  checks: VerifyCheck[];
}

export interface EngineStatus {
  engine: EngineName;
  displayName: string;
  reachable: boolean;
  activeTarget: Target | null;
  switchedAt: string | null;
  blue: TableMetrics;
  green: TableMetrics;
  rowDiff: number;
  amountDiff: number;
  backfill: BackfillProgress;
  lastVerification: VerifyResult | null;
  inSync: boolean;
  issues: string[];
  error: string | null;
  // 仅 Superset 语义层有值：blue / green 两侧的 dataset、chart、dashboard 数量
  blueObjects: ObjectMetrics | null;
  greenObjects: ObjectMetrics | null;
}

export interface OperationRecord {
  id: number;
  type: string;
  status: OperationStatus;
  engineScope: EngineScope;
  message: string;
  detail: Record<string, unknown>;
  startedAt: string;
  finishedAt: string | null;
  durationMs: number;
}

export interface SyncStatus {
  timestamp: string;
  environment: string;
  version: string;
  healthy: boolean;
  synchronizedState: boolean;
  operationInProgress: boolean;
  currentOperation: OperationRecord | null;
  engines: EngineStatus[];
  recentOperations: OperationRecord[];
}

export interface ServiceInfo {
  name: string;
  version: string;
  environment: string;
  timestamp: string;
  javaVersion: string;
}

export interface ProblemDetail {
  title?: string;
  detail?: string;
  status?: number;
  fields?: Record<string, string>;
}

export class ApiError extends Error {
  readonly status: number;
  readonly problem: ProblemDetail | null;

  constructor(message: string, status: number, problem: ProblemDetail | null) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.problem = problem;
  }
}

const API_BASE = (import.meta.env.VITE_API_BASE as string | undefined) ?? '';

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(`${API_BASE}${path}`, {
    ...init,
    headers: {
      Accept: 'application/json',
      ...(init?.body ? { 'Content-Type': 'application/json' } : {}),
      ...init?.headers,
    },
  });

  if (!response.ok) {
    let problem: ProblemDetail | null = null;
    try {
      problem = (await response.json()) as ProblemDetail;
    } catch {
      problem = null;
    }
    const message = problem?.detail || problem?.title || `请求失败（HTTP ${response.status}）`;
    throw new ApiError(message, response.status, problem);
  }

  if (response.status === 204) {
    return undefined as T;
  }
  return (await response.json()) as T;
}

export interface BackfillOptions {
  engine?: EngineScope;
  batchSize?: number;
  chBatchSize?: number;
}

export const api = {
  status: () => request<SyncStatus>('/api/status'),
  info: () => request<ServiceInfo>('/api/info'),
  backfill: (options: BackfillOptions = {}) =>
    request<OperationRecord>('/api/operations/backfill', {
      method: 'POST',
      body: JSON.stringify({
        engine: options.engine ?? 'ALL',
        batchSize: options.batchSize ?? 500,
        chBatchSize: options.chBatchSize ?? 50000,
      }),
    }),
  verify: (engine: EngineScope = 'ALL') =>
    request<OperationRecord>('/api/operations/verify', {
      method: 'POST',
      body: JSON.stringify({ engine }),
    }),
  switchTarget: (engine: EngineScope, target: Target, force = false) =>
    request<OperationRecord>('/api/operations/switch', {
      method: 'POST',
      body: JSON.stringify({ engine, target: target.toLowerCase(), force }),
    }),
  rollback: (engine: EngineScope = 'ALL') =>
    request<OperationRecord>('/api/operations/rollback', {
      method: 'POST',
      body: JSON.stringify({ engine }),
    }),
  pipeline: (options: BackfillOptions = {}) =>
    request<OperationRecord>('/api/operations/pipeline', {
      method: 'POST',
      body: JSON.stringify({
        engine: options.engine ?? 'ALL',
        batchSize: options.batchSize ?? 500,
        chBatchSize: options.chBatchSize ?? 50000,
      }),
    }),
};

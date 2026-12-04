-- V006 应用侧审计：跨副本共享最近一次校验结果与操作历史
-- 由 Java 服务读写；不影响蓝绿切换本身的表结构

CREATE TABLE IF NOT EXISTS meta.sync_verifications (
    id          bigserial PRIMARY KEY,
    engine      text        NOT NULL,
    passed      boolean     NOT NULL,
    checks      jsonb       NOT NULL,
    verified_at timestamptz NOT NULL,
    duration_ms integer     NOT NULL
);

CREATE INDEX IF NOT EXISTS sync_verifications_engine_verified_idx
    ON meta.sync_verifications (engine, verified_at DESC);

CREATE TABLE IF NOT EXISTS meta.sync_operations (
    id             bigserial PRIMARY KEY,
    operation_type text        NOT NULL,
    status         text        NOT NULL,
    engine_scope   text        NOT NULL DEFAULT 'ALL',
    message        text        NOT NULL DEFAULT '',
    detail         jsonb       NOT NULL DEFAULT '{}'::jsonb,
    started_at     timestamptz NOT NULL,
    finished_at    timestamptz NOT NULL,
    duration_ms    integer     NOT NULL
);

CREATE INDEX IF NOT EXISTS sync_operations_started_idx
    ON meta.sync_operations (started_at DESC);

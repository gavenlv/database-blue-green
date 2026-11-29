-- V002 扩展阶段（Expand）
-- ClickHouse 蓝绿的真实动因：排序键 / 分区键 / 引擎变更必须新建表重建
-- 1) 蓝表补新列（元数据操作，代价低）
-- 2) 建绿表：排序键改为 (currency, created_at, id)
-- 3) 回填进度表
-- 注意：ClickHouse 没有触发器与事务，双写必须由写入方完成（本 PoC 由脚本模拟）。
--       不要用两张表互建的物化视图做双向双写，会形成级联写入死循环。

ALTER TABLE bluegreen.orders_blue ADD COLUMN IF NOT EXISTS note String DEFAULT '';

CREATE TABLE IF NOT EXISTS bluegreen.orders_green (
    id          UInt64,
    customer_id UInt64,
    amount      Decimal(12, 2),
    status      LowCardinality(String),
    created_at  DateTime64(3, 'UTC'),
    currency    LowCardinality(String) DEFAULT 'CNY',
    note        String DEFAULT '',
    _version    UInt64
)
ENGINE = ReplacingMergeTree(_version)
ORDER BY (currency, created_at, id);

CREATE TABLE IF NOT EXISTS bluegreen.backfill_progress (
    table_name String,
    last_id    UInt64,
    completed  UInt8 DEFAULT 0,
    updated_at DateTime64(3, 'UTC') DEFAULT now64(3)
)
ENGINE = ReplacingMergeTree(updated_at)
ORDER BY table_name;

INSERT INTO bluegreen.backfill_progress VALUES ('orders', 0, 0, now64(3));

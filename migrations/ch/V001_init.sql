-- V001 基线：蓝表 + 稳定读入口视图 + 状态表
-- ClickHouse 没有外键与事务，写入语义依赖 ReplacingMergeTree(_version) 去重
-- 所有对象收拢在 bluegreen 库内，避免污染共享集群

CREATE DATABASE IF NOT EXISTS bluegreen;

CREATE TABLE IF NOT EXISTS bluegreen.orders_blue (
    id          UInt64,
    customer_id UInt64,
    amount      Decimal(12, 2),
    status      LowCardinality(String),
    created_at  DateTime64(3, 'UTC'),
    currency    LowCardinality(String) DEFAULT 'CNY',
    _version    UInt64
)
ENGINE = ReplacingMergeTree(_version)
ORDER BY (created_at, id);

-- 稳定读入口：FINAL 保证读到去重后的最新版本
CREATE VIEW IF NOT EXISTS bluegreen.api_orders AS
SELECT id, customer_id, amount, status, created_at, currency
FROM bluegreen.orders_blue FINAL;

CREATE TABLE IF NOT EXISTS bluegreen.bluegreen_state (
    name          String,
    active_target String,
    switched_at   DateTime64(3, 'UTC') DEFAULT now64(3)
)
ENGINE = ReplacingMergeTree(switched_at)
ORDER BY name;

INSERT INTO bluegreen.bluegreen_state VALUES ('orders', 'blue', now64(3));

-- 基线数据：20 万单
INSERT INTO bluegreen.orders_blue
SELECT
    number + 1                                        AS id,
    (number % 500) + 1                                AS customer_id,
    toDecimal64(100 + (number % 900), 2)              AS amount,
    ['created', 'paid', 'shipped'][1 + (number % 3)]  AS status,
    now64(3) - toIntervalSecond(number % 86400)       AS created_at,
    'CNY'                                             AS currency,
    toUInt64(toUnixTimestamp64Milli(now64(3)))        AS _version
FROM numbers(200000);
